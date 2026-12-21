import AppKit
import DictationCore
import SwiftUI
import XCTest

/// Import and export of the personal dictionary through the app layer:
/// merges reach the store, every outcome is named, a locked dictionary
/// refuses the same way it refuses edits.
@MainActor
final class DictionaryImportExportTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func file(_ pairs: [(String, String)]) throws -> Data {
        try DictionaryTransfer.export(
            pairs.map { DictionaryReplacement(spoken: $0.0, written: $0.1) }
        )
    }

    func testLargeDictionaryIncludesLateTermsInExportAndRecognition() throws {
        let state = harness.makeState()
        let pairs = (1...250).map { ("team number \($0)", "Team\($0)") }
        state.importDictionary(from: try file(pairs + [("team last", "Team250")]))
        let saved = try DictionaryTransfer.readBundle(state.exportedDictionary())
        XCTAssertEqual(saved.replacements.count, 251)
        let hints = AppState.vocabularyTerms(from: saved.replacements)
        XCTAssertEqual(hints.count, 250)
        XCTAssertTrue(hints.contains("Team250"))
        let merged = FieldContextTerms.merge(dictionary: hints, fieldContext: ["Recent"])
        XCTAssertTrue(merged.contains("Team250"))
    }

    func testImportMergesAndReportsCounts() async throws {
        let state = harness.makeState()
        state.addReplacement(spoken: "sentry", written: "Centry")

        state.importDictionary(from: try file([
            ("Sentry", "Sentry"),
            ("poust girls", "Postgres"),
        ]))

        XCTAssertEqual(
            state.replacements.map(\.written), ["Sentry", "Postgres"],
            "same spoken phrase updates in place, new phrases append"
        )
        XCTAssertEqual(state.lastNotice?.kind, .info)
        XCTAssertEqual(state.lastNotice?.message, "Imported 1 phrase, updated 1 phrase.")
    }

    /// The merge survives a relaunch — it went through the store, not just
    /// the published property.
    func testImportedPhrasesPersist() async throws {
        let state = harness.makeState()
        state.importDictionary(from: try file([("a", "A"), ("b", "B")]))
        XCTAssertEqual(state.lastNotice?.message, "Imported 2 phrases.")

        let secondLaunch = harness.makeState()
        XCTAssertEqual(secondLaunch.replacements.map(\.spoken), ["a", "b"])
    }

    func testForeignFileIsRefusedAndNothingChanges() async throws {
        let state = harness.makeState()
        state.addReplacement(spoken: "keep", written: "me")
        let before = state.replacements

        state.importDictionary(from: Data("{\"someOtherApp\": true}".utf8))

        XCTAssertEqual(state.replacements, before)
        XCTAssertEqual(state.lastNotice?.kind, .failure)
        XCTAssertEqual(state.lastNotice?.message, "This file is not a Ramble dictionary.")
    }

    func testFileThatChangesNothingSaysSo() async throws {
        let state = harness.makeState()
        state.addReplacement(spoken: "sentry", written: "Sentry")

        state.importDictionary(from: try state.exportedDictionary())

        XCTAssertEqual(state.lastNotice?.kind, .info)
        XCTAssertEqual(
            state.lastNotice?.message,
            "Nothing to import. Every phrase in the file is already in the dictionary."
        )
    }

    /// A dictionary that couldn't be read is write-locked for imports exactly
    /// as it is for edits: a merge into a half-loaded list would overwrite
    /// what the person accumulated.
    func testLockedDictionaryRefusesImport() async throws {
        harness.defaults.set(Data("junk".utf8), forKey: "replacements")
        let state = harness.makeState()
        XCTAssertNotNil(state.dictionaryProblem)

        state.importDictionary(from: try file([("a", "A")]))

        XCTAssertTrue(state.replacements.isEmpty)
        XCTAssertEqual(state.lastNotice?.kind, .warning)
        XCTAssertEqual(state.lastNotice?.message, state.dictionaryProblem?.message)
    }

    /// Round trip through the app layer: what leaves as a file comes back
    /// whole, including per-entry behavior flags.
    func testExportRoundTripsThroughAppState() async throws {
        let state = harness.makeState()
        state.addReplacement(spoken: "центр", written: "Sentry")

        let data = try state.exportedDictionary()
        harness.defaults.removeObject(forKey: "replacements")
        let fresh = harness.makeState()
        XCTAssertTrue(fresh.replacements.isEmpty)

        fresh.importDictionary(from: data)

        XCTAssertEqual(fresh.replacements.map(\.spoken), ["центр"])
        XCTAssertEqual(fresh.replacements.map(\.written), ["Sentry"])
    }

    func testVoiceSnippetsPersistAndRoundTripInDictionaryExport() async throws {
        let state = harness.makeState()
        state.addSnippet(trigger: "my calendar", expansion: "https://cal.com/mik")
        state.addReplacement(spoken: "центр", written: "Sentry")
        XCTAssertEqual(state.snippets.map(\.trigger), ["my calendar"])

        let relaunched = harness.makeState()
        XCTAssertEqual(relaunched.snippets.map(\.expansion), ["https://cal.com/mik"])

        let data = try state.exportedDictionary()
        harness.defaults.removeObject(forKey: "replacements")
        harness.defaults.removeObject(forKey: "voiceSnippets")
        let fresh = harness.makeState()
        XCTAssertTrue(fresh.snippets.isEmpty)

        fresh.importDictionary(from: data)

        XCTAssertEqual(fresh.replacements.map(\.written), ["Sentry"])
        XCTAssertEqual(fresh.snippets.map(\.trigger), ["my calendar"])
        XCTAssertEqual(fresh.snippets.map(\.expansion), ["https://cal.com/mik"])

        fresh.removeSnippets(at: IndexSet(integer: 0))
        XCTAssertTrue(fresh.snippets.isEmpty)
    }

    func testSyncLinkAndHandoffImportThroughAppState() async throws {
        let state = harness.makeState()
        state.addReplacement(spoken: "open ramble", written: "OpenRamble")
        state.addSnippet(trigger: "my site", expansion: "https://openramble.org")

        let syncURL = try state.dictionarySyncURL()
        let handoffData = try DictionarySyncLink.handoffPayload(state.replacements, snippets: state.snippets)

        harness.defaults.removeObject(forKey: "replacements")
        harness.defaults.removeObject(forKey: "voiceSnippets")
        let fresh = harness.makeState()
        XCTAssertTrue(fresh.replacements.isEmpty)

        fresh.receiveOpenedFiles([syncURL])
        XCTAssertEqual(fresh.replacements.map(\.written), ["OpenRamble"])
        XCTAssertEqual(fresh.snippets.map(\.expansion), ["https://openramble.org"])
        XCTAssertTrue(fresh.pendingOpenedFiles.isEmpty)

        harness.defaults.removeObject(forKey: "replacements")
        harness.defaults.removeObject(forKey: "voiceSnippets")
        let handoffTarget = harness.makeState()
        handoffTarget.receiveHandoffDictionary(handoffData)
        XCTAssertEqual(handoffTarget.replacements.map(\.written), ["OpenRamble"])
        XCTAssertEqual(handoffTarget.snippets.map(\.trigger), ["my site"])
    }

    func testOpenedDictionaryJSONMergesInsteadOfImportingAsAudio() async throws {
        let state = harness.makeState()
        let tempFile = FileManager.default.temporaryDirectory
            .appending(path: "openramble-test-dict-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        try file([("codex", "Codex")]).write(to: tempFile)

        state.receiveOpenedFiles([tempFile])

        XCTAssertEqual(state.replacements.map(\.written), ["Codex"])
        XCTAssertTrue(state.pendingOpenedFiles.isEmpty)
    }

    func testExternalStoreChangeReloadsLiveOnNotification() async throws {
        let state = harness.makeState()
        XCTAssertTrue(state.replacements.isEmpty)

        // Simulate `openramble dictionary import` writing directly to UserDefaults
        let externalWords = ReplacementsStore(defaults: harness.defaults, key: "replacements")
        try externalWords.save([DictionaryReplacement(spoken: "antigravity", written: "Antigravity")])
        let externalSnippets = SnippetsStore(defaults: harness.defaults, key: "voiceSnippets")
        try externalSnippets.save([VoiceSnippet(trigger: "my repo", expansion: "mikwiseman/openramble")])

        state.reloadDictionaryFromStore()

        XCTAssertEqual(state.replacements.map(\.written), ["Antigravity"])
        XCTAssertEqual(state.snippets.map(\.expansion), ["mikwiseman/openramble"])
    }

    func testAddDictionaryWordSupportsTaughtWordAndVariantsWithoutDuplicates() {
        let state = harness.makeState()

        state.addDictionaryWord(written: "Antigravity")
        state.addDictionaryWord(written: "Antigravity")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинатор")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинейтер")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинатор")

        let groups = DictionaryWordGroup.group(state.replacements)
        XCTAssertEqual(groups.map(\.written), ["Antigravity", "Wai Combinator"])
        XCTAssertTrue(groups[0].variants.isEmpty)
        XCTAssertEqual(groups[1].variants.map(\.spoken), ["вай комбинатор", "вай комбинейтер"])
    }

    func testRemoveReplacementsByIDsDeletesSingleVariantOrWholeGroup() {
        let state = harness.makeState()
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинатор")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинейтер")
        state.addDictionaryWord(written: "Antigravity")

        let firstVariantID = state.replacements[0].id
        state.removeReplacements(ids: [firstVariantID])
        XCTAssertEqual(state.replacements.map(\.spoken), ["вай комбинейтер", "Antigravity"])

        let waiGroup = DictionaryWordGroup.group(state.replacements)[0]
        state.removeReplacements(ids: Set(waiGroup.entries.map(\.id)))
        XCTAssertEqual(state.replacements.map(\.written), ["Antigravity"])
    }

    func testDictionarySyncPopoverRendersCleanly() async throws {
        let state = harness.makeState()
        state.addDictionaryWord(written: "OpenRamble", heardAs: "open ramble")
        state.addDictionaryWord(written: "OpenRamble", heardAs: "open rumble")
        state.addDictionaryWord(written: "OpenRamble", heardAs: "опен рамбл")
        state.addDictionaryWord(written: "OpenRamble", heardAs: "оупен рамбл")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинатор")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинейтор")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинейтер")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинетр")
        state.addDictionaryWord(written: "Wai Combinator", heardAs: "way combinator")
        state.addDictionaryWord(written: "Antigravity")
        state.addDictionaryWord(written: "Моспроект")
        state.importDictionary(from: try DictionaryTransfer.export([
            DictionaryReplacement(spoken: "столи", written: "Stoli", inflects: false, noAcousticBoost: true, allowsPhoneticMatching: false),
        ]))
        state.addSnippet(trigger: "my repo", expansion: "https://github.com/mikwiseman/openramble")

        let popover = DictionarySyncPopover(state: state, syncLinkCopied: .constant(false))
        let popoverSize = NSHostingView(rootView: popover).fittingSize
        XCTAssertGreaterThan(popoverSize.width, 250)
        XCTAssertGreaterThan(popoverSize.height, 250)

        let settings = SettingsView(state: state, pane: .dictionary).frame(width: 720, height: 640)
        let settingsSize = NSHostingView(rootView: settings).fittingSize
        XCTAssertEqual(settingsSize.width, 720, accuracy: 1)

        // With >8 word groups, the inline filter bar appears cleanly inside Words.
        for extra in ["Bauspiel", "SwiftEye", "WaiPay", "WaiGoals", "WaiMoney", "OpenAccs", "ElevenLabs"] {
            state.addDictionaryWord(written: extra)
        }
        let filteredSettings = SettingsView(state: state, pane: .dictionary).frame(width: 720, height: 640)
        let filteredSize = NSHostingView(rootView: filteredSettings).fittingSize
        XCTAssertEqual(filteredSize.width, 720, accuracy: 1)

        if let outDir = ProcessInfo.processInfo.environment["OPENRAMBLE_RENDER_SYNC_SHOTS"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_RENDER_SYNC_SHOTS"] {
            let dir = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let renders: [(String, AnyView, NSSize, NSAppearance.Name)] = [
                ("dictionary-settings-dark.png", AnyView(filteredSettings.environment(\.colorScheme, .dark)), NSSize(width: 720, height: 640), .darkAqua),
                ("dictionary-settings-light.png", AnyView(filteredSettings.environment(\.colorScheme, .light)), NSSize(width: 720, height: 640), .aqua),
                ("sync-popover.png", AnyView(popover.background(Color(nsColor: .windowBackgroundColor))), popoverSize, .darkAqua),
            ]
            for (name, view, size, appearanceName) in renders {
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: appearanceName)
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try png.write(to: dir.appending(path: name))
                    }
                }
            }
        }
    }
}

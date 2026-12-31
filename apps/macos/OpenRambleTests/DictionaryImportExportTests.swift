import AppKit
import DictationCore
import RambleDevices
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

    func testLockedSnippetsRefuseAMixedImportBeforeItChangesWords() throws {
        let data = Data("junk".utf8)
        harness.defaults.set(data, forKey: "voiceSnippets")
        let state = harness.makeState()
        XCTAssertNotNil(state.snippetsProblem)
        state.importDictionary(from: try DictionaryTransfer.export(
            [DictionaryReplacement(spoken: "alpha", written: "A1")],
            snippets: [VoiceSnippet(trigger: "link", expansion: "https://example.com")]
        ))
        XCTAssertEqual(state.lastNotice?.kind, .warning)
        XCTAssertEqual(state.lastNotice?.message, state.snippetsProblem?.message)
        XCTAssertTrue(state.replacements.isEmpty)
        XCTAssertTrue(state.snippets.isEmpty)
        XCTAssertEqual(harness.defaults.data(forKey: "voiceSnippets"), data)

        state.importDictionary(from: try file([("alpha", "A1")]))
        XCTAssertEqual(state.replacements.map(\.written), ["A1"])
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

    // MARK: - The person's other devices

    func testWordsFromOtherDevicesTakeThePlaceOfThoseHere() async throws {
        let state = harness.makeState()
        state.addReplacement(spoken: "центр", written: "Sentry")
        state.addSnippet(trigger: "my site", expansion: "https://openramble.org")

        try state.write(words: [DictionaryReplacement(spoken: "codex", written: "Codex")], snippets: nil)
        XCTAssertEqual(state.replacements.map(\.written), ["Codex"])
        XCTAssertEqual(state.snippets.map(\.trigger), ["my site"], "nothing was said about snippets")

        try state.write(words: state.replacements, snippets: [])
        let relaunched = harness.makeState()
        XCTAssertEqual(relaunched.replacements.map(\.written), ["Codex"])
        XCTAssertTrue(relaunched.snippets.isEmpty)
    }

    func testAnUnreadableDictionaryIsNotToldAsAnEmptyOne() async throws {
        let foreign = Data("written by another version".utf8)
        harness.defaults.set(foreign, forKey: "replacements")
        let state = harness.makeState()

        XCTAssertNil(state.sharedWords, "an empty list would take every word out on the other devices")
        XCTAssertThrowsError(try state.write(words: [], snippets: []))
        XCTAssertEqual(harness.defaults.data(forKey: "replacements"), foreign)
    }

    func testThisMacAnnouncesNothingBeforeADeviceIsAdded() async throws {
        let state = harness.makeState()
        let devices = try XCTUnwrap(state.devices)
        XCTAssertEqual(devices.view, DevicesView())
        XCTAssertFalse(devices.isRefused)
        XCTAssertEqual(state.allNumbers, state.rambleStats)
    }
}

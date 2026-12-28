import DictationCore
import LocalASR
import XCTest

/// A deletion that failed is finished later, and may never take what came since.
@MainActor
final class KeptAfterADeletionTests: XCTestCase {
    private var harness: AppHarness!
    private var support: URL!

    override func setUp() async throws {
        harness = try AppHarness()
        support = try AppPaths(root: harness.root).support()
    }

    override func tearDown() async throws {
        unlockEverything()
        harness.tearDown()
    }

    private func unlockEverything() {
        let files = FileManager.default.enumerator(at: harness.root, includingPropertiesForKeys: nil)
        for case let file as URL in files?.allObjects ?? [] { try? lock(file, isOn: false) }
    }

    /// Locked in the Finder, a file can't be deleted.
    private func lock(_ file: URL, isOn: Bool = true) throws {
        try FileManager.default.setAttributes([.immutable: isOn], ofItemAtPath: file.path)
    }

    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    private func voice(_ number: Int, on microphone: String? = "desk") -> VoiceLockProfile {
        var embedding = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        embedding[number] = 1
        return VoiceLockProfile(embedding: embedding, enrolledSeconds: 15, sampleCount: 1, enrolledDeviceUID: microphone)
    }

    // MARK: - Dictations

    private var store: DictationHistoryStore {
        DictationHistoryStore(directory: support.appending(path: "History", directoryHint: .isDirectory))
    }

    /// Dictates `text`, with some sound to it.
    @discardableResult
    private func dictate(_ text: String) throws -> URL {
        let sound = harness.root.appending(path: "\(UUID().uuidString).wav")
        try writeAbandonedTestWAV(to: sound, isClosed: true)
        let entry = try XCTUnwrap(store.record(text: text, audio: sound, limit: DictationHistoryStore.keepAll).first)
        return try XCTUnwrap(store.audioURL(for: entry))
    }

    /// One sound can't be deleted. The person goes on dictating.
    func testADictationAfterAFailedDeleteAllStays() throws {
        let old = try dictate("Old words")
        let state = harness.makeState()
        try lock(old)
        state.clearHistory()
        XCTAssertTrue(state.historyClearFailed)
        XCTAssertTrue(exists(old))

        try lock(old, isOn: false)
        let new = try dictate("New words")
        let next = harness.makeState()
        XCTAssertEqual(next.history.map(\.text), ["New words"])
        XCTAssertTrue(exists(new))
        XCTAssertFalse(exists(old), "and the old sound is gone at last")
        XCTAssertFalse(next.historyClearFailed)
    }

    /// The list itself can't be deleted, and then holds old words and new ones.
    func testAListThatHasGoneOnIsNotDeleted() throws {
        try dictate("Old words")
        let state = harness.makeState()
        let list = support.appending(path: "History/history.json")
        try lock(list)
        state.clearHistory()
        XCTAssertTrue(state.historyClearFailed)

        try lock(list, isOn: false)
        let new = try dictate("New words")
        let next = harness.makeState()
        XCTAssertEqual(next.history.first?.text, "New words")
        XCTAssertTrue(exists(new))
        XCTAssertTrue(next.historyClearFailed, "and Ramble says that nothing was deleted")

        next.clearHistory()
        XCTAssertTrue(next.history.isEmpty)
        XCTAssertFalse(next.historyClearFailed)
        XCTAssertFalse(exists(new))
    }

    // MARK: - The voice

    func testAVoiceTaughtAfterAFailedForgetStays() throws {
        let state = harness.makeState()
        XCTAssertTrue(state.saveVoice(voice(0)))
        let file = try XCTUnwrap(state.voiceLockStore).fileURL
        try lock(file)
        state.resetVoiceLockProfile()
        XCTAssertNil(state.voiceLockProfile, "the old voice is used no more, whatever the disk says")
        XCTAssertTrue(exists(file))

        try lock(file, isOn: false)
        XCTAssertTrue(state.saveVoice(voice(1)))
        XCTAssertEqual(harness.makeState().voiceLockProfile?.embedding, voice(1).embedding)
    }

    /// The same, but the new voice was taught to an older version, which knows of no note.
    func testAVoiceTaughtToAnOlderVersionStays() throws {
        let state = harness.makeState()
        XCTAssertTrue(state.saveVoice(voice(0)))
        let kept = try XCTUnwrap(state.voiceLockStore)
        try lock(kept.fileURL)
        state.resetVoiceLockProfile()
        try lock(kept.fileURL, isOn: false)
        try kept.replaceAll(with: voice(1))

        XCTAssertEqual(harness.makeState().voiceLockProfile?.embedding, voice(1).embedding)
    }

    func testAVoiceThatCouldNotBeForgottenIsNotUsedAndGoesLater() throws {
        let state = harness.makeState()
        XCTAssertTrue(state.saveVoice(voice(0)))
        let file = try XCTUnwrap(state.voiceLockStore).fileURL
        try lock(file)
        state.resetVoiceLockProfile()

        let next = harness.makeState()
        XCTAssertNil(next.voiceLockProfile)
        XCTAssertNotNil(next.problem(of: .forgetMyVoice))
        try lock(file, isOn: false)
        XCTAssertNil(harness.makeState().problem(of: .forgetMyVoice))
        XCTAssertFalse(exists(file))
    }

    /// A sister, or anybody else whose voice is as like as two peas.
    func testSomebodyWhoSoundsAlikeKeepsTheirVoice() throws {
        let known = VoiceprintStore(fileURL: support.appending(path: "voiceprints.json"))
        try known.upsert(name: "Maya", embedding: voice(0).embedding)
        let state = harness.makeState()
        XCTAssertTrue(state.saveVoice(voice(0)))
        state.resetVoiceLockProfile()
        XCTAssertEqual(state.voiceprints.map(\.name), ["Maya"])
        XCTAssertEqual(known.load().map(\.name), ["Maya"])
    }

    // MARK: - Back to an older version, and forward again

    func testTheNewestNumbersWinAfterAnOlderVersion() throws {
        let long = Date(timeIntervalSince1970: 1_750_000_000), lately = Date(timeIntervalSince1970: 1_750_100_000)
        var state = harness.makeState()
        state.voiceOfferState.recordShown(.voice, at: long)
        XCTAssertNil(harness.defaults.object(forKey: AppState.voiceOfferStateKey))

        // The older version finds no numbers, counts anew, and keeps them where it always did.
        var counted = VoiceOfferState()
        counted.recordShown(.whisper, at: lately)
        let usual = ["desk": UsualVoice(of: lately)]
        harness.defaults.set(try JSONEncoder().encode(counted), forKey: AppState.voiceOfferStateKey)
        harness.defaults.set(try JSONEncoder().encode(usual), forKey: AppState.usualVoicesKey)

        for start in 1...2 {
            state = harness.makeState()
            XCTAssertEqual(state.voiceOfferState, counted, "start \(start)")
            XCTAssertNil(harness.defaults.object(forKey: AppState.voiceOfferStateKey))
            XCTAssertNil(harness.defaults.object(forKey: AppState.usualVoicesKey))
        }
        XCTAssertEqual(state.usualVoices, usual)
    }
}

@testable import DictationCore
@testable import LocalASR
import XCTest

/// Whispering has no switch. What it gains from most is a download, so whoever whispers
/// English or Russian without it is asked, and nothing comes by itself.
@MainActor
final class BetterEnglishOfferTests: XCTestCase {
    private var harness: AppHarness!
    private var overlay: DictationOverlay!
    private var now = Date(timeIntervalSince1970: 1_798_272_000)

    override func setUp() async throws {
        harness = try AppHarness()
        overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(60))
        harness.overlayOverride = overlay
    }

    override func tearDown() async throws {
        harness.downloader.release()
        harness.tearDown()
    }

    func testTheFirstEnglishWhisperOffersTheDownloadAndOneClickFetchesIt() async throws {
        let state = try await makeState()
        try await dictate(state, whispered: false)
        XCTAssertNil(overlay.shownTake.voiceOffer, "an ordinary voice is asked nothing")

        try await dictate(state, whispered: true)
        let offer = try XCTUnwrap(overlay.shownTake.voiceOffer)
        XCTAssertEqual(offer.kind, .betterEnglish)
        XCTAssertTrue(offer.message.contains("7 MB"), offer.message)
        XCTAssertEqual(state.voicePack.asked, [], "nothing comes by itself")

        overlay.shownTake.triggerVoiceOfferAction()
        XCTAssertEqual(state.voicePack.asked, [[.englishHelper]])
        XCTAssertEqual(overlay.shownTake.outcome, .modelComes)
        XCTAssertNil(state.requestedPlace, "the person stays where they are")

        now += 2 * 86_400
        try await dictate(state, whispered: true)
        XCTAssertNil(overlay.shownTake.voiceOffer, "it is on its way")
    }

    func testNotNowIsAnAnswer() async throws {
        let state = try await makeState()
        try await dictate(state, whispered: true)
        overlay.shownTake.dismissVoiceOfferAsNotNow()
        XCTAssertEqual(state.voicePack.asked, [])
        now += 30 * 86_400
        try await dictate(state, whispered: true)
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertEqual(state.voiceOfferState.betterEnglish.shownCount, 1)
    }

    /// Home leads to a whisper that is only tried. Another offer on top of it would be too much,
    /// and it would take the place of the one after a real whisper.
    func testATriedWhisperIsAskedNothing() async throws {
        let state = try await makeState()
        let session = DictationSessionID()
        state.practise(session, isForThePad: true)
        state.evaluateVoiceOfferAfterTake(
            samples: LeadingEnglishAppTests.sound(whispered: true), notice: nil, of: session
        )
        XCTAssertNil(state.voiceOfferTask)
        try await dictate(state, whispered: true)
        XCTAssertEqual(overlay.shownTake.voiceOffer?.kind, .betterEnglish)
    }

    /// Whoever whispers Russian is asked about the Russian one.
    func testARussianWhisperOffersTheRussianModel() async throws {
        let state = try await makeState(models: [.englishHelper, .russianHelper])
        harness.transcription.text = Self.russian
        try await dictate(state, whispered: false)
        XCTAssertNil(overlay.shownTake.voiceOffer)
        try await dictate(state, whispered: true)
        XCTAssertEqual(overlay.shownTake.voiceOffer?.kind, .betterRussian)
        overlay.shownTake.triggerVoiceOfferAction()
        XCTAssertEqual(state.voicePack.asked, [[.russianHelper]])
        XCTAssertEqual(overlay.shownTake.outcome, .modelComes)
    }

    /// Each writes its own language, so it would do nothing for another one.
    func testAWhisperInAnotherLanguageIsNotAskedAboutEnglish() async throws {
        let state = try await makeState()
        harness.transcription.text = Self.russian
        try await dictate(state, whispered: true)
        XCTAssertNil(overlay.shownTake.voiceOffer)
    }

    // MARK: Helpers

    private static let russian = "Позвони, пожалуйста, завтра в типографию и спроси про бумагу."

    private func makeState(models: [VoiceBundleItem] = [.englishHelper]) async throws -> AppState {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #endif
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.transcription.text = "We should call the printer tomorrow and ask about the paper."
        let state = harness.makeState()
        state.voicePack.open(VoicePackStore(
            modelsRoot: try AppPaths(root: harness.root).models(),
            manifests: Dictionary(uniqueKeysWithValues: models.map { ($0, ModelManifest(
                modelID: "test-\($0)", repository: "example/model", revision: String(repeating: "a", count: 40),
                runtimeVersion: "test", quantization: "test", license: "MIT",
                files: [.init(path: "model.gguf", byteCount: 7_000_000, sha256: String(repeating: "1", count: 64))]
            )) }),
            downloader: harness.downloader, retryDelay: .zero, memory: 16 << 30
        ))
        state.isOverFullScreenTalk = { false }
        state.voiceOfferClock = { [weak self] in self?.now ?? .distantPast }
        await state.refreshModelState()
        await state.voicePack.refresh()
        try await waitUntil { state.isEngineReady }
        XCTAssertFalse(state.writesEnglish)
        XCTAssertFalse(state.diarizationModelState.isReady, "a new person hasn't fetched what tells voices apart")
        return state
    }

    /// Says one sentence and waits until Ramble has thought about an offer.
    private func dictate(_ state: AppState, whispered: Bool) async throws {
        await harness.capture.setBufferedSamples(LeadingEnglishAppTests.sound(whispered: whispered))
        let before = await harness.inserter.insertedTexts.count
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        try await waitUntil { state.voiceOfferTask == nil }
        let after = await harness.inserter.insertedTexts.count
        XCTAssertEqual(after, before + 1)
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<30_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out", file: file, line: line)
    }
}

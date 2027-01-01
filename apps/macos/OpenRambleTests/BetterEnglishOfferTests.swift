@testable import DictationCore
@testable import LocalASR
import XCTest

/// Whispering has no switch. What it gains from most is a download, so whoever whispers
/// English or Russian without it is asked, and nothing comes by itself.
@MainActor
final class BetterEnglishOfferTests: XCTestCase {
    private var harness: AppHarness!
    private var now = Date(timeIntervalSince1970: 1_798_272_000)

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.downloader.release()
        harness.tearDown()
    }

    func testTheFirstEnglishWhisperOffersTheDownloadAndOneClickFetchesIt() async throws {
        let state = try await makeState()
        try await dictate(state, whispered: false)
        XCTAssertNil(state.homeOffer, "an ordinary voice is asked nothing")

        try await dictate(state, whispered: true)
        let offer = try XCTUnwrap(state.homeOffer)
        XCTAssertEqual(offer.kind, .betterEnglish)
        XCTAssertTrue(offer.message.contains("7 MB"), offer.message)
        XCTAssertEqual(state.voicePack.asked, [], "nothing comes by itself")

        state.openVoiceOffer(offer.kind)
        XCTAssertEqual(state.voicePack.asked, [[.englishHelper]])
        XCTAssertNil(state.requestedPlace, "the person stays where they are")

        now += 2 * 86_400
        try await dictate(state, whispered: true)
        XCTAssertNil(state.homeOffer, "it is on its way")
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
        XCTAssertEqual(state.homeOffer?.kind, .betterEnglish)
    }

    /// Whoever whispers Russian is asked about the Russian one.
    func testARussianWhisperOffersTheRussianModel() async throws {
        let state = try await makeState(models: [.englishHelper, .russianHelper])
        harness.transcription.text = Self.russian
        try await dictate(state, whispered: false)
        XCTAssertNil(state.homeOffer)
        try await dictate(state, whispered: true)
        XCTAssertEqual(state.homeOffer?.kind, .betterRussian)
        state.openVoiceOffer(.betterRussian)
        XCTAssertEqual(state.voicePack.asked, [[.russianHelper]])
    }

    /// Each writes its own language, so it would do nothing for another one.
    func testAWhisperInAnotherLanguageIsNotAskedAboutEnglish() async throws {
        let state = try await makeState()
        harness.transcription.text = Self.russian
        try await dictate(state, whispered: true)
        XCTAssertNil(state.homeOffer)
    }

    /// Ordinary Russian dictation offers the Russian model quietly on Home after the
    /// third Russian dictation, with size and plain copy; nothing downloads without a click,
    /// and one click downloads and switches it on.
    func testTheThirdRussianDictationOffersTheRussianModelAndOneClickSwitchesItOn() async throws {
        let state = try await makeState(models: [.englishHelper, .russianHelper])
        state.checksWordsTwice = false
        harness.transcription.text = Self.russian

        for _ in 1..<RussianModelOfferPolicy.requiredDictations {
            try await dictate(state, whispered: false)
            XCTAssertNil(state.homeOffer)
            XCTAssertEqual(state.voicePack.asked, [])
        }

        try await dictate(state, whispered: false)
        let offer = try XCTUnwrap(state.homeOffer)
        XCTAssertEqual(offer.kind, .betterRussian)
        XCTAssertTrue(offer.message.contains("7 MB"), offer.message)
        XCTAssertEqual(offer.dismissTitle, L10n.tr("Not now"))
        XCTAssertEqual(state.voicePack.asked, [], "nothing comes without a click")
        XCTAssertTrue(state.shownLanguageModels.contains(.russian), "stays findable in Settings")

        state.openVoiceOffer(.betterRussian)
        XCTAssertTrue(state.checksWordsTwice, "one click switches it on")
        XCTAssertEqual(state.voicePack.asked, [[.russianHelper]])
        XCTAssertEqual(state.russianGetsBetter?.isOnItsWay, true)
        XCTAssertNil(state.shownHomeOffer)
        XCTAssertNil(state.requestedPlace, "the person stays where they are")

        now += 2 * 86_400
        try await dictate(state, whispered: false)
        XCTAssertNil(state.homeOffer, "it is on its way")
    }

    /// "Not now" clears the Russian offer and suppresses it for good, while keeping
    /// the switch findable in Settings.
    func testNotNowOnTheRussianOfferIsRespectedForGood() async throws {
        let state = try await makeState(models: [.englishHelper, .russianHelper])
        harness.transcription.text = Self.russian

        for _ in 0..<RussianModelOfferPolicy.requiredDictations {
            try await dictate(state, whispered: false)
        }
        XCTAssertEqual(state.homeOffer?.kind, .betterRussian)
        state.dismissVoiceOffer(.betterRussian)
        XCTAssertNil(state.homeOffer)
        XCTAssertEqual(state.voicePack.asked, [])
        XCTAssertTrue(state.shownLanguageModels.contains(.russian))

        now += 30 * 86_400
        try await dictate(state, whispered: false)
        XCTAssertNil(state.homeOffer)
        try await dictate(state, whispered: true)
        XCTAssertNil(state.homeOffer, "whisper path respects Not now too")
    }

    /// Short disk space holds off the Russian offer until room frees up, and once seen
    /// on Home it never repeats from ordinary Russian speech.
    func testRussianOfferHoldsOffWhenShortOfDiskSpaceAndShowsOnce() async throws {
        let state = try await makeState(models: [.englishHelper, .russianHelper])
        state.voiceOfferFreeSpaceBytes = { 500_000_000 }
        harness.transcription.text = Self.russian
        for _ in 0..<RussianModelOfferPolicy.requiredDictations {
            try await dictate(state, whispered: false)
            XCTAssertNil(state.homeOffer)
        }
        state.voiceOfferFreeSpaceBytes = { 10_000_000_000 }
        try await dictate(state, whispered: false)
        XCTAssertEqual(state.homeOffer?.kind, .betterRussian)
        state.homeOfferWasSeen()
        now += 30 * 86_400
        try await dictate(state, whispered: false)
        XCTAssertNil(state.homeOffer)
    }

    /// An 8 GB Mac cannot run the second Russian model, so it is never offered
    /// and never stores Russian dictation counts.
    func testRussianOfferNeverAppearsOnAnEightGigabyteMac() async throws {
        let small = try await makeState(models: [.englishHelper, .russianHelper], memory: 8 << 30)
        harness.transcription.text = Self.russian
        for _ in 0..<RussianModelOfferPolicy.requiredDictations {
            try await dictate(small, whispered: false)
            XCTAssertNil(small.homeOffer)
        }
        XCTAssertEqual(small.voiceOfferState.russianDictations, 0)
        XCTAssertFalse(small.shownLanguageModels.contains(.russian))
    }

    /// Both offers never appear at the same time, nor on the same day.
    func testRussianOfferNeverAppearsAlongsideOrOnTheSameDayAsEnglishOffer() async throws {
        let state = try await makeState(models: [.englishHelper, .russianHelper])
        state.voiceOfferFreeSpaceBytes = { 10_000_000_000 }
        harness.transcription.text = "We should call the printer tomorrow and ask about the paper."
        try await dictate(state, whispered: true)
        XCTAssertEqual(state.homeOffer?.kind, .betterEnglish)
        harness.transcription.text = Self.russian
        for _ in 0..<RussianModelOfferPolicy.requiredDictations {
            try await dictate(state, whispered: false)
            XCTAssertEqual(state.homeOffer?.kind, .betterEnglish, "existing unseen offer stays alone")
        }
        state.homeOfferWasSeen()
        try await dictate(state, whispered: false)
        XCTAssertNil(state.homeOffer, "not on the same day as the English offer")
        now += 86_400
        try await dictate(state, whispered: false)
        XCTAssertEqual(state.homeOffer?.kind, .betterRussian)
    }

    // MARK: Helpers

    private static let russian = "Позвони, пожалуйста, завтра в типографию и спроси про бумагу."

    private func makeState(
        models: [VoiceBundleItem] = [.englishHelper],
        memory: UInt64 = 16 << 30
    ) async throws -> AppState {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #endif
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.transcription.text = "We should call the printer tomorrow and ask about the paper."
        let state = harness.makeState()
        state.secondEars.memory = memory
        state.voicePack.open(VoicePackStore(
            modelsRoot: try AppPaths(root: harness.root).models(),
            manifests: Dictionary(uniqueKeysWithValues: models.map { ($0, ModelManifest(
                modelID: "test-\($0)", repository: "example/model", revision: String(repeating: "a", count: 40),
                runtimeVersion: "test", quantization: "test", license: "MIT",
                files: [.init(path: "model.gguf", byteCount: 7_000_000, sha256: String(repeating: "1", count: 64))]
            )) }),
            downloader: harness.downloader, retryDelay: .zero, memory: memory
        ))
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

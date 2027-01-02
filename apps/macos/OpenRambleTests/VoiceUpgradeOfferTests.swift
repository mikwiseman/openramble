import DictationCore
import LocalASR
import XCTest

@MainActor
final class VoiceUpgradeOfferTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    func testOfferPolicyPresentsOncePerModelIDWhenIdleAndOnboarded() {
        XCTAssertTrue(
            VoiceUpgradePolicy.shouldPresentLaunchOffer(
                onboardingCompleted: true,
                upgradeState: .notInstalled,
                availableModelID: "openramble-voice-v2-gguf",
                lastSeenModelID: nil,
                isRecognitionInProgress: false,
                isAlreadyPresented: false
            )
        )
        XCTAssertFalse(
            VoiceUpgradePolicy.shouldPresentLaunchOffer(
                onboardingCompleted: true,
                upgradeState: .notInstalled,
                availableModelID: "openramble-voice-v2-gguf",
                lastSeenModelID: "openramble-voice-v2-gguf",
                isRecognitionInProgress: false,
                isAlreadyPresented: false
            )
        )
        XCTAssertTrue(
            VoiceUpgradePolicy.shouldPresentLaunchOffer(
                onboardingCompleted: true,
                upgradeState: .notInstalled,
                availableModelID: "openramble-voice-v5-gguf",
                lastSeenModelID: "openramble-voice-v4-gguf",
                isRecognitionInProgress: false,
                isAlreadyPresented: false
            )
        )
        XCTAssertFalse(
            VoiceUpgradePolicy.shouldPresentLaunchOffer(
                onboardingCompleted: false,
                upgradeState: .notInstalled,
                availableModelID: "openramble-voice-v2-gguf",
                lastSeenModelID: nil,
                isRecognitionInProgress: false,
                isAlreadyPresented: false
            )
        )
        XCTAssertFalse(
            VoiceUpgradePolicy.shouldPresentLaunchOffer(
                onboardingCompleted: true,
                upgradeState: .notInstalled,
                availableModelID: "openramble-voice-v2-gguf",
                lastSeenModelID: nil,
                isRecognitionInProgress: true,
                isAlreadyPresented: false
            )
        )
    }

    func testMenuCueFormatsAvailableProgressFinishingRetryAndDisappears() {
        L10n.shared.language = .english
        defer { L10n.shared.language = .english }

        XCTAssertNil(VoiceUpgradeMenuCue.make(upgradeState: nil, upgradeName: "OpenRamble Voice v2"))
        XCTAssertEqual(
            VoiceUpgradeMenuCue.make(upgradeState: .notInstalled, upgradeName: "OpenRamble Voice v2"),
            .available(title: "Update to OpenRamble Voice v2…")
        )
        XCTAssertEqual(
            VoiceUpgradeMenuCue.make(
                upgradeState: .downloading(receivedBytes: 210, totalBytes: 500),
                upgradeName: "OpenRamble Voice v2"
            ),
            .updating(title: "Updating speech model · 42%", fraction: 0.42)
        )
        XCTAssertEqual(
            VoiceUpgradeMenuCue.make(
                upgradeState: .verifying(checked: 1, total: 11),
                upgradeName: "OpenRamble Voice v2"
            ),
            .updating(title: "Finishing speech model update", fraction: nil)
        )
        XCTAssertEqual(
            VoiceUpgradeMenuCue.make(
                upgradeState: .failed(.download("offline")),
                upgradeName: "OpenRamble Voice v2"
            ),
            .failed(title: "Retry OpenRamble Voice v2 update")
        )
    }

    func testMenuSectionsPlacesUpgradeRowAtVeryTopOnlyWhileIdle() {
        let pending = MenuSections.sections(
            state: .idle,
            isDictationReady: true,
            wordsAreWaiting: false,
            recoveryStorageFaulted: false,
            takes: 0,
            hasVoiceUpgrade: true
        )
        XCTAssertEqual(pending.first, [.voiceUpgrade])

        let listening = MenuSections.sections(
            state: .listening,
            isDictationReady: true,
            wordsAreWaiting: false,
            recoveryStorageFaulted: false,
            takes: 0,
            hasVoiceUpgrade: true
        )
        XCTAssertEqual(listening.first, [.statusLine])
    }

    func testAnUpdateWaitsIfHomeAlreadyTaughtSomethingToday() async throws {
        try harness.installPreviousModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let state = harness.makeState()
        let now = Date()
        state.voiceOfferState.otherHintAt = now
        await state.refreshModelState()
        XCTAssertFalse(state.isVoiceUpgradeOfferPresented)
        state.voiceOfferClock = { now + 86_401 }
        state.evaluateVoiceUpgradeOffer()
        XCTAssertTrue(state.isVoiceUpgradeOfferPresented)
        XCTAssertFalse(state.voiceOfferState.canSuggest(at: now + 86_402))
    }

    func testExistingOnboardedMacShowsUpgradeOfferOnceAndNamesItsModel() async throws {
        try harness.installPreviousModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertEqual(state.activeModelName, "OpenRamble Voice v4")
        XCTAssertTrue(state.isVoiceUpgradeOfferPresented)
        XCTAssertEqual(
            state.voiceUpgradeMenuCue,
            .available(title: "Update to OpenRamble Voice v5…")
        )

        let settingsCard = ModelStatus.make(
            state: state.modelState,
            place: .settings,
            downloadMegabytes: state.remainingDownloadMegabytes,
            modelName: state.activeModelName
        )
        XCTAssertEqual(settingsCard.title, "OpenRamble Voice v4")

        state.dismissVoiceUpgradeOffer()
        XCTAssertFalse(state.isVoiceUpgradeOfferPresented)

        // Second refresh in same modelID must stay dismissed cleanly.
        await state.refreshModelState()
        XCTAssertFalse(state.isVoiceUpgradeOfferPresented)
    }

    /// The small model that tells voices apart is offered with its size while
    /// it is missing, and not a word is said of it when it is here.
    func testTheSpeakerModelIsOfferedOnlyWhileItIsMissing() {
        L10n.shared.language = .english
        let ready = ModelState.ready(directory: URL(fileURLWithPath: "/tmp/s"))
        XCTAssertNil(ModelStatus.speakerSupplement(for: ready, megabytes: 14))

        let missing = ModelStatus.speakerSupplement(for: .notInstalled, megabytes: 14)
        XCTAssertEqual(missing?.actionTitle, "Download · 14 MB")
        XCTAssertEqual(missing?.actionRole, .install)
    }

    func testPreviousUserWithExistingSpeakerIDOnlyRemainsVoiceModelMB() async throws {
        try harness.installPreviousModelMarker()
        try harness.installDiarizationModelMarker()
        let state = harness.makeState()

        await state.refreshModelState()

        XCTAssertTrue(state.diarizationModelState.isReady)
        XCTAssertEqual(state.remainingDownloadMegabytes, 894)
        XCTAssertEqual(state.fullModelDownloadMegabytes, 908)
    }
}

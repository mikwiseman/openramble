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

    func testExistingOnboardedMacShowsUpgradeOfferOnceAndExposesPreviousBadge() async throws {
        try harness.installPreviousModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertTrue(state.isUsingPreviousModel)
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
            modelName: state.activeModelName,
            isUsingPrevious: state.isUsingPreviousModel,
            speakerState: state.diarizationModelState,
            speakerMegabytes: state.diarizationModelMegabytes
        )
        XCTAssertEqual(settingsCard.title, "OpenRamble Voice v4")
        XCTAssertEqual(settingsCard.badge, ModelStatus.Badge(title: "Previous", role: .previous))

        state.dismissVoiceUpgradeOffer()
        XCTAssertFalse(state.isVoiceUpgradeOfferPresented)

        // Second refresh in same modelID must stay dismissed cleanly.
        await state.refreshModelState()
        XCTAssertFalse(state.isVoiceUpgradeOfferPresented)
    }

    func testActiveSettingsCardDisplaysActiveBadgeAndInlineMissingSpeakerSupplement() {
        L10n.shared.language = .english
        let active = ModelStatus.make(
            state: .ready(directory: URL(fileURLWithPath: "/tmp/m")),
            place: .settings,
            downloadMegabytes: 0,
            modelName: "OpenRamble Voice v2",
            isUsingPrevious: false,
            speakerState: .ready(directory: URL(fileURLWithPath: "/tmp/s")),
            speakerMegabytes: 14
        )
        XCTAssertEqual(active.title, "OpenRamble Voice v2")
        XCTAssertEqual(active.badge, ModelStatus.Badge(title: "Active", role: .active))
        XCTAssertNil(active.supplement)

        let missingSpeaker = ModelStatus.make(
            state: .ready(directory: URL(fileURLWithPath: "/tmp/m")),
            place: .settings,
            downloadMegabytes: 14,
            modelName: "OpenRamble Voice v2",
            isUsingPrevious: false,
            speakerState: .notInstalled,
            speakerMegabytes: 14
        )
        XCTAssertEqual(missingSpeaker.badge, ModelStatus.Badge(title: "Active", role: .active))
        XCTAssertEqual(missingSpeaker.supplement?.actionTitle, "Download · 14 MB")
        XCTAssertEqual(missingSpeaker.supplement?.actionRole, .install)
    }

    func testPreviousUserWithExistingSpeakerIDOnlyRemainsVoiceModelMB() async throws {
        try harness.installPreviousModelMarker()
        try harness.installDiarizationModelMarker()
        let state = harness.makeState()

        await state.refreshModelState()

        XCTAssertTrue(state.isUsingPreviousModel)
        XCTAssertTrue(state.diarizationModelState.isReady)
        XCTAssertEqual(state.remainingDownloadMegabytes, 894)
        XCTAssertEqual(state.fullModelDownloadMegabytes, 908)
    }
}

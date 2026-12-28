import DictationCore
import Foundation
import XCTest

final class ThreeMicPolicyTests: XCTestCase {
    private func eligibleInput(
        isFeatureEnabled: Bool = true,
        isAppleSilicon: Bool = true,
        isBuiltInDevice: Bool = true,
        inputStreamCount: Int = 1,
        currentChannelCount: Int = 1,
        sampleRate: Double = 48_000,
        isHoggedByOtherProcess: Bool = false,
        isRunningSomewhere: Bool = false,
        hasSharedMicrophoneFeed: Bool = false
    ) -> ThreeMicEligibilityInput {
        ThreeMicEligibilityInput(
            isFeatureEnabled: isFeatureEnabled,
            isAppleSilicon: isAppleSilicon,
            isBuiltInDevice: isBuiltInDevice,
            inputStreamCount: inputStreamCount,
            currentChannelCount: currentChannelCount,
            sampleRate: sampleRate,
            isHoggedByOtherProcess: isHoggedByOtherProcess,
            isRunningSomewhere: isRunningSomewhere,
            hasSharedMicrophoneFeed: hasSharedMicrophoneFeed
        )
    }

    func testThreeMicrophonesAreOffUntilTheirSwitchIsOn() {
        XCTAssertFalse(ThreeMicSettings.defaultEnabled)
        XCTAssertEqual(ThreeMicSettings.enabledKey, "threeMicrophonesEnabled")
        let suiteName = "three-mic-default-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(ThreeMicSettings.isEnabled(in: defaults))
        defaults.set(true, forKey: ThreeMicSettings.enabledKey)
        XCTAssertTrue(ThreeMicSettings.isEnabled(in: defaults))
        defaults.set(false, forKey: ThreeMicSettings.enabledKey)
        XCTAssertFalse(ThreeMicSettings.isEnabled(in: defaults))
    }

    func testLiveModeIsDefaultAndOfflineComparisonIsBehindItsOwnSwitch() {
        XCTAssertFalse(ThreeMicSettings.defaultOfflineComparison)
        XCTAssertEqual(ThreeMicSettings.offlineComparisonKey, "threeMicrophonesOfflineJoin")
        let suiteName = "three-mic-mode-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(ThreeMicSettings.joinMode(in: defaults), .live)
        defaults.set(true, forKey: ThreeMicSettings.offlineComparisonKey)
        XCTAssertEqual(ThreeMicSettings.joinMode(in: defaults), .offline)
        defaults.set(false, forKey: ThreeMicSettings.offlineComparisonKey)
        XCTAssertEqual(ThreeMicSettings.joinMode(in: defaults), .live)
    }

    func testEligibleAppleSiliconBuiltInAt48kAnd16k() {
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(sampleRate: 48_000)),
            .useThreeMic
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(sampleRate: 16_000)),
            .useThreeMic
        )
    }

    func testEveryUnsupportedCaseFallsBackSilently() {
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(isFeatureEnabled: false)),
            .fallback(.featureDisabled)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(isAppleSilicon: false)),
            .fallback(.unsupportedArchitecture)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(hasSharedMicrophoneFeed: true)),
            .fallback(.sharedFeedActive)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(isBuiltInDevice: false)),
            .fallback(.notBuiltIn)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(isHoggedByOtherProcess: true)),
            .fallback(.hoggedByOtherProcess)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(isRunningSomewhere: true)),
            .fallback(.deviceBusyInCall)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(inputStreamCount: 2)),
            .fallback(.multipleInputStreams)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(sampleRate: 44_100)),
            .fallback(.unsupportedSampleRate)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(currentChannelCount: 3)),
            .fallback(.unexpectedChannelCount)
        )
        XCTAssertEqual(
            ThreeMicEligibilityPolicy.evaluate(eligibleInput(currentChannelCount: 0)),
            .fallback(.unexpectedChannelCount)
        )
    }
}

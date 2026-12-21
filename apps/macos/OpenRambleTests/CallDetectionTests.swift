import XCTest

final class CallDetectionTests: XCTestCase {
    func testRequiresSustainedTicksBeforePresenting() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 2)
        let signal = CallDetectionSignal(
            microphoneActive: true,
            runningBundleIDs: ["us.zoom.xos", "com.apple.Notes"],
            frontmostBundleID: "com.apple.Notes",
            openRambleBusy: false
        )

        XCTAssertEqual(policy.evaluate(signal), .none)
        XCTAssertEqual(policy.evaluate(signal), .present(appName: "Zoom"))
        // Already presented: stays quiet on subsequent ticks.
        XCTAssertEqual(policy.evaluate(signal), .none)
    }

    func testPrefersFrontmostDedicatedCallApp() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        let signal = CallDetectionSignal(
            microphoneActive: true,
            runningBundleIDs: ["us.zoom.xos", "com.apple.FaceTime"],
            frontmostBundleID: "com.apple.FaceTime",
            openRambleBusy: false
        )

        XCTAssertEqual(policy.evaluate(signal), .present(appName: "FaceTime"))
    }

    func testBrowserOnlyReportsGenericCallAndNonCallAppsStaySilent() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)

        let nonCall = CallDetectionSignal(
            microphoneActive: true,
            runningBundleIDs: ["com.apple.QuickTimePlayerX"],
            frontmostBundleID: "com.apple.QuickTimePlayerX",
            openRambleBusy: false
        )
        XCTAssertEqual(policy.evaluate(nonCall), .none)

        let browser = CallDetectionSignal(
            microphoneActive: true,
            runningBundleIDs: ["com.google.Chrome"],
            frontmostBundleID: "com.apple.Notes",
            openRambleBusy: false
        )
        XCTAssertEqual(policy.evaluate(browser), .present(appName: nil))
    }

    func testSnoozeSuppressesUntilMicrophoneStops() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        let active = CallDetectionSignal(
            microphoneActive: true,
            runningBundleIDs: ["com.tinyspeck.slackmacgap"],
            frontmostBundleID: "com.tinyspeck.slackmacgap",
            openRambleBusy: false
        )
        let silent = CallDetectionSignal(
            microphoneActive: false,
            runningBundleIDs: ["com.tinyspeck.slackmacgap"],
            frontmostBundleID: "com.tinyspeck.slackmacgap",
            openRambleBusy: false
        )

        XCTAssertEqual(policy.evaluate(active), .present(appName: "Slack"))
        policy.snooze()
        // Same call still active: never nags again.
        XCTAssertEqual(policy.evaluate(active), .none)
        // Call ends, then a new call starts later.
        XCTAssertEqual(policy.evaluate(silent), .none)
        XCTAssertEqual(policy.evaluate(active), .present(appName: "Slack"))
    }

    func testBusyDismissesBannerAndSuppressesUntilSilence() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        let active = CallDetectionSignal(
            microphoneActive: true,
            runningBundleIDs: ["us.zoom.xos"],
            frontmostBundleID: "us.zoom.xos",
            openRambleBusy: false
        )
        let busy = CallDetectionSignal(
            microphoneActive: true,
            runningBundleIDs: ["us.zoom.xos"],
            frontmostBundleID: "us.zoom.xos",
            openRambleBusy: true
        )

        XCTAssertEqual(policy.evaluate(active), .present(appName: "Zoom"))
        XCTAssertEqual(policy.evaluate(busy), .dismiss)
        // Stopping recording while the same call continues does not immediately re-prompt.
        XCTAssertEqual(policy.evaluate(active), .none)
    }

    /// The offer to record a call is on unless the person turned it off. It
    /// only offers: nothing records until they click Record.
    @MainActor
    func testTheOfferToRecordACallIsOnByDefault() throws {
        XCTAssertTrue(SettingsDefaults.detectCalls)
        let harness = try AppHarness()
        harness.defaults.removeObject(forKey: "detectCalls")
        let state = harness.makeState()
        defer { state.detectCalls = false }
        XCTAssertTrue(state.detectCalls)
        XCTAssertEqual(state.meetingState, .idle, "an offer never starts a recording by itself")
    }
}

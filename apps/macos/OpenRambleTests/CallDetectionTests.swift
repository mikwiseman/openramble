import AppKit
import XCTest

final class CallDetectionTests: XCTestCase {
    private let telegram = CallDetectionSignal(microphoneUsers: ["ru.keepcoder.Telegram"])
    private let whatsapp = CallDetectionSignal(microphoneUsers: ["net.whatsapp.WhatsApp"])
    private let silent = CallDetectionSignal(microphoneUsers: [])

    func testDoesNotGuessWhatsAppWhenTelegramIsAlsoUsingTheMic() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        let simultaneous = CallDetectionSignal(microphoneUsers: ["net.whatsapp.WhatsApp", "ru.keepcoder.Telegram"])
        XCTAssertEqual(policy.evaluate(simultaneous), .present(appName: nil))
    }

    func testCodexDictationNeverInvitesARecordingEvenWithAnotherMicClient() {
        for id in ["com.openai.codex", "com.openai.codex.helper", "com.openai.chat"] {
            var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
            let dictating = CallDetectionSignal(microphoneUsers: [id])
            XCTAssertEqual(policy.evaluate(dictating), .none)
            XCTAssertEqual(policy.evaluate(whatsapp), .present(appName: "WhatsApp"))
            let mixed = CallDetectionSignal(microphoneUsers: [id, "net.whatsapp.WhatsApp"])
            XCTAssertEqual(policy.evaluate(mixed), .dismiss)
            XCTAssertEqual(policy.evaluate(mixed), .none)
            XCTAssertEqual(policy.evaluate(dictating), .none)
        }
    }

    func testAnUnrelatedHelperCannotImpersonateACallingApp() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        XCTAssertEqual(policy.evaluate(.init(microphoneUsers: ["net.whatsapp.WhatsApp.helperTool"])), .none)
    }

    func testDismissalDoesNotSpreadThroughOverlappingCalls() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        XCTAssertEqual(policy.evaluate(whatsapp), .present(appName: "WhatsApp"))
        policy.snooze()
        XCTAssertEqual(policy.evaluate(.init(microphoneUsers: whatsapp.microphoneUsers + telegram.microphoneUsers)), .none)
        XCTAssertEqual(policy.evaluate(telegram), .present(appName: "Telegram"))
    }

    func testTelegramDesktopHasItsOwnBundleID() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        let desktop = CallDetectionSignal(microphoneUsers: ["com.tdesktop.Telegram"])
        XCTAssertEqual(policy.evaluate(desktop), .present(appName: "Telegram"))
    }

    func testNewCallCannotInheritTicksOrBannerFromPreviousApp() {
        var policy = CallDetectionPolicy()
        XCTAssertEqual(policy.evaluate(whatsapp), .none)
        XCTAssertEqual(policy.evaluate(telegram), .none)
        XCTAssertEqual(policy.evaluate(telegram), .present(appName: "Telegram"))
        XCTAssertEqual(policy.evaluate(whatsapp), .dismiss)
        XCTAssertEqual(policy.evaluate(whatsapp), .present(appName: "WhatsApp"))
        XCTAssertEqual(policy.evaluate(whatsapp), .none)
        XCTAssertEqual(policy.evaluate(silent), .dismiss)
    }

    func testUnrelatedRecorderDoesNotTriggerOrKeepAnOldOffer() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        let other = CallDetectionSignal(microphoneUsers: ["com.apple.QuickTimePlayerX"])
        XCTAssertEqual(policy.evaluate(other), .none)
        XCTAssertEqual(policy.evaluate(telegram), .present(appName: "Telegram"))
        XCTAssertEqual(policy.evaluate(other), .dismiss)
        XCTAssertEqual(policy.evaluate(CallDetectionSignal(microphoneUsers: [nil])), .none)
    }

    func testBrowserAndLegacyDetectionNeverNameAnApp() {
        for signal in [
            CallDetectionSignal(microphoneUsers: ["com.google.Chrome.helper"]),
            CallDetectionSignal(microphoneUsers: ["com.apple.Safari"]),
            CallDetectionSignal(microphoneUsers: ["us.zoom.xos", nil]),
            CallDetectionSignal(microphoneUsers: [], unidentifiedCall: true),
        ] {
            var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
            XCTAssertEqual(policy.evaluate(signal), .present(appName: nil))
        }
    }

    func testSnoozeFollowsTheCallButDoesNotHideANewSource() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        XCTAssertEqual(policy.evaluate(telegram), .present(appName: "Telegram"))
        policy.snooze()
        XCTAssertEqual(policy.evaluate(telegram), .none)
        XCTAssertEqual(policy.evaluate(whatsapp), .present(appName: "WhatsApp"))
        policy.snooze()
        XCTAssertEqual(policy.evaluate(silent), .none)
        XCTAssertEqual(policy.evaluate(whatsapp), .present(appName: "WhatsApp"))
    }

    func testBusyDismissesBannerAndSuppressesUntilCallStops() {
        var policy = CallDetectionPolicy(requiredConsecutiveTicks: 1)
        let busy = CallDetectionSignal(microphoneUsers: telegram.microphoneUsers, openRambleBusy: true)
        XCTAssertEqual(policy.evaluate(telegram), .present(appName: "Telegram"))
        XCTAssertEqual(policy.evaluate(busy), .dismiss)
        XCTAssertEqual(policy.evaluate(telegram), .none)
        XCTAssertEqual(policy.evaluate(silent), .none)
        XCTAssertEqual(policy.evaluate(telegram), .present(appName: "Telegram"))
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

    /// While nobody can see the Mac there is no timer, and turning the offer
    /// off is final: coming back does not turn it on again.
    @MainActor
    func testTheDetectorRestsAndGoesOn() {
        let detector = CallDetector(pollInterval: 60)
        detector.wake()
        XCTAssertFalse(detector.isRunning, "never started, so there is nothing to go on with")

        detector.start(isOpenRambleBusy: { false }, onPresent: { _ in }, onDismiss: {})
        XCTAssertTrue(detector.isRunning)
        detector.rest()
        XCTAssertFalse(detector.isRunning)
        detector.wake()
        XCTAssertTrue(detector.isRunning)

        detector.stop()
        detector.wake()
        XCTAssertFalse(detector.isRunning)
    }

    /// Round the glass the window goes on, for its shadow. A click there went nowhere.
    @MainActor
    func testAClickBesideTheOfferIsForTheAppBelow() {
        let offer = CallDetectionBanner(), question = StillRecordingBanner()
        let before = NSApplication.shared.windows
        offer.show(appName: nil, onRecord: {}, onDismiss: {})
        question.show(.question(callEnded: false, onKeepGoing: {}, onStop: {}))
        defer {
            offer.close()
            question.close()
        }
        let panels = NSApplication.shared.windows.filter { !before.contains($0) }.compactMap { $0 as? ButtonsPanel }
        XCTAssertEqual(panels.count, 2)
        for panel in panels {
            let glass = panel.frame.insetBy(dx: FloatingPanel.margin, dy: FloatingPanel.margin)
            panel.pointerMoved(to: CGPoint(x: glass.midX, y: glass.midY))
            XCTAssertFalse(panel.ignoresMouseEvents)
            panel.pointerMoved(to: CGPoint(x: glass.midX, y: glass.minY - 4))
            XCTAssertTrue(panel.ignoresMouseEvents)
        }
    }
}

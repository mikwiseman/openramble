import XCTest
@testable import DictationCore

final class HardwareTriggerTests: XCTestCase {
    func testSupportedMouseSideButtonsExcludePrimaryLeftAndRightClicks() {
        XCTAssertFalse(HardwareTriggerPolicy.isSupportedMouseSideButton(0))
        XCTAssertFalse(HardwareTriggerPolicy.isSupportedMouseSideButton(1))
        XCTAssertFalse(HardwareTriggerPolicy.isSupportedMouseSideButton(2))
        XCTAssertTrue(HardwareTriggerPolicy.isSupportedMouseSideButton(3))
        XCTAssertTrue(HardwareTriggerPolicy.isSupportedMouseSideButton(4))
        XCTAssertFalse(HardwareTriggerPolicy.isSupportedMouseSideButton(5), "a five-button mouse ends at 4")
    }

    /// macOS counts the buttons from zero: the one people call Button 4 (Back)
    /// arrives as 3, and Button 5 (Forward) as 4.
    func testMouseSideButtonDefaultsAreBackAndForward() {
        let defaults = HardwareTriggerPolicy.mouseSideButtonDefaults()
        XCTAssertEqual(defaults.count, 2)
        XCTAssertEqual(defaults[0].source, .mouseSideButton(buttonNumber: 3))
        XCTAssertEqual(defaults[1].source, .mouseSideButton(buttonNumber: 4))

        var policy = HardwareTriggerPolicy(bindings: [
            HardwareTriggerBinding(
                source: .mouseSideButton(buttonNumber: 0),
                gesture: .holdToTalk
            )
        ])
        XCTAssertEqual(
            policy.handle(.down(source: .mouseSideButton(buttonNumber: 0), timestamp: 1.0), isCurrentlyRecording: false),
            .ignore
        )
    }

    func testHoldToTalkStartsOnDownAndStopsOnMatchingUp() throws {
        var policy = HardwareTriggerPolicy(bindings: HardwareTriggerPolicy.mouseSideButtonDefaults())
        let back = HardwareTriggerSource.mouseSideButton(buttonNumber: 3)

        let startCmd = policy.handle(.down(source: back, timestamp: 10.0), isCurrentlyRecording: false)
        XCTAssertEqual(startCmd, .start(handsFree: false))

        let unrelatedUp = policy.handle(
            .up(source: .mouseSideButton(buttonNumber: 4), timestamp: 10.5),
            isCurrentlyRecording: true
        )
        XCTAssertEqual(unrelatedUp, .ignore)

        let stopCmd = policy.handle(.up(source: back, timestamp: 12.0), isCurrentlyRecording: true)
        XCTAssertEqual(stopCmd, .stop)
    }

    func testBluetoothClickerTapToToggleStartsAndStopsHandsFree() {
        let clicker = HardwareTriggerPolicy.bluetoothClickerDefault()
        var policy = HardwareTriggerPolicy(bindings: [clicker])

        XCTAssertEqual(
            policy.handle(.down(source: clicker.source, timestamp: 1.0), isCurrentlyRecording: false),
            .start(handsFree: true)
        )
        // Release does not stop a tap-to-toggle session.
        XCTAssertEqual(
            policy.handle(.up(source: clicker.source, timestamp: 1.1), isCurrentlyRecording: true),
            .ignore
        )
        // Second press stops it.
        XCTAssertEqual(
            policy.handle(.down(source: clicker.source, timestamp: 5.0), isCurrentlyRecording: true),
            .stop
        )
    }

    func testDoubleTapToggleRequiresTwoPressesInsideWindow() {
        let key = HardwareTriggerSource.keyboardShortcut(keyCode: 63, modifiers: 0)
        var policy = HardwareTriggerPolicy(
            bindings: [
                HardwareTriggerBinding(
                    source: key,
                    gesture: .doubleTapToggle
                )
            ],
            doubleTapWindowSeconds: 0.35
        )

        XCTAssertEqual(policy.handle(.down(source: key, timestamp: 1.0), isCurrentlyRecording: false), .ignore)
        // Too late (> 0.35s) resets first tap.
        XCTAssertEqual(policy.handle(.down(source: key, timestamp: 1.6), isCurrentlyRecording: false), .ignore)
        // Second tap within 0.2s starts hands-free shape mode.
        XCTAssertEqual(
            policy.handle(.down(source: key, timestamp: 1.8), isCurrentlyRecording: false),
            .start(handsFree: true)
        )
        // Single tap stops while recording.
        XCTAssertEqual(policy.handle(.down(source: key, timestamp: 8.0), isCurrentlyRecording: true), .stop)
    }

    func testDualActionShortcutsDistinguishCleanVerbatimAndShapeMode() {
        let cleanSource = HardwareTriggerSource.keyboardShortcut(keyCode: 49, modifiers: 1)
        let shapeSource = HardwareTriggerSource.keyboardShortcut(keyCode: 49, modifiers: 3)
        var policy = HardwareTriggerPolicy(bindings: [
            HardwareTriggerBinding(source: cleanSource, gesture: .holdToTalk),
            HardwareTriggerBinding(source: shapeSource, gesture: .holdToTalk),
        ])

        XCTAssertEqual(
            policy.handle(.down(source: cleanSource, timestamp: 1.0), isCurrentlyRecording: false),
            .start(handsFree: false)
        )
        XCTAssertEqual(policy.handle(.up(source: cleanSource, timestamp: 2.0), isCurrentlyRecording: true), .stop)

        XCTAssertEqual(
            policy.handle(.down(source: shapeSource, timestamp: 3.0), isCurrentlyRecording: false),
            .start(handsFree: false)
        )
    }
}

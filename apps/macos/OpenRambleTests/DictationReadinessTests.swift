import DictationCore
import Foundation
import LocalASR
import XCTest

/// What a person will hear in response to a key press that does not start anything.
///
/// Silence in response to a click is indistinguishable from a broken application. Each
/// the reason must be named in words, and this is checked by a table.
final class DictationReadinessTests: XCTestCase {
    private func reason(
        accessibility: Bool = true,
        microphone: Bool = true,
        model: ModelState = .ready(directory: URL(fileURLWithPath: "/tmp/engine")),
        engineReady: Bool = true
    ) -> NoticeTopic? {
        let reason = DictationReadiness.reason(
            accessibilityGranted: accessibility,
            microphoneGranted: microphone,
            modelState: model,
            isEngineReady: engineReady
        )
        XCTAssertNotEqual(reason?.message, "")
        return reason?.topic
    }

    func testScenario001() {
        XCTAssertNil(reason())
    }

    /// The warm-up window is the very place where there was deaf silence before: everything
    /// installed, everything is issued, but the key does not work for tens of seconds.
    func testScenario002() {
        XCTAssertEqual(reason(engineReady: false), .modelIsLoading, "not “the model is not installed”")
        XCTAssertEqual(reason(model: .downloading(receivedBytes: 10, totalBytes: 100)), .modelIsLoading)
    }

    /// What only the person can put right has a button that leads there. Where waiting is all
    /// there is to do, there is none.
    func testScenario003() {
        XCTAssertEqual(reason(accessibility: false), .typingIsOff)
        XCTAssertEqual(reason(microphone: false), .microphoneIsOff)
        XCTAssertEqual(reason(model: .notInstalled), .modelIsMissing)
        XCTAssertEqual(reason(model: .repairRequired("checksum")), .modelIsBroken)
        XCTAssertEqual(reason(model: .failed(.cancelled)), .modelIsBroken)
        for topic in [NoticeTopic.typingIsOff, .microphoneIsOff, .modelIsMissing, .modelIsBroken] {
            XCTAssertEqual(topic.button, .openRamble, "\(topic)")
        }
        XCTAssertNil(NoticeTopic.modelIsLoading.button)
    }

    /// Permissions are more important than the model: without them, no model will help, and call
    /// downloading a person half a gigabyte before he gave out the microphone is a lie.
    func testScenario008() {
        XCTAssertEqual(reason(microphone: false, model: .notInstalled), .microphoneIsOff)
    }
}

import AVFoundation
import XCTest
@testable import DictationAudio
import DictationCore

final class DeviceContinuityTests: XCTestCase {
    /// A take that goes on with another microphone, whose samples come at another rate.
    func testWhatOneMicrophoneLostStaysAsLongAsItWas() {
        let continuity = DeviceContinuity()
        continuity.begin(with: .other)
        continuity.observe(sampleTime: 0, frames: 480, sampleRate: 48_000)
        continuity.observe(sampleTime: 480 + 4_800, frames: 480, sampleRate: 48_000)
        XCTAssertEqual(continuity.lost / .seconds(1), 0.1, accuracy: 1e-6)

        continuity.begin(with: .other)
        XCTAssertEqual(continuity.lost / .seconds(1), 0.1, accuracy: 1e-6)
        continuity.observe(sampleTime: 90_000, frames: 160, sampleRate: 16_000)
        XCTAssertEqual(continuity.lost / .seconds(1), 0.1, accuracy: 1e-6)
        continuity.observe(sampleTime: 90_000 + 160 + 1_600, frames: 160, sampleRate: 16_000)
        XCTAssertEqual(continuity.lost / .seconds(1), 0.2, accuracy: 1e-6)
        continuity.begin(with: .other)
        continuity.recordGap(.milliseconds(300))
        XCTAssertEqual(continuity.lost / .seconds(1), 0.5, accuracy: 1e-6)
    }
}

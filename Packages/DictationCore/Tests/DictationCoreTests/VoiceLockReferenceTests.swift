@testable import DictationCore
import XCTest

/// Voice Lock on a microphone it has not been taught on.
final class VoiceLockReferenceTests: XCTestCase {
    private func profile(_ uid: String?, seconds: Double, updated: TimeInterval = 0) -> VoiceLockProfile {
        var vector = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        vector[0] = 1
        return VoiceLockProfile(
            embedding: vector, enrolledSeconds: seconds, sampleCount: 1,
            enrolledDeviceUID: uid, updatedAt: Date(timeIntervalSince1970: updated)
        )
    }

    private func profiles(_ list: VoiceLockProfile...) -> [String: VoiceLockProfile] {
        Dictionary(uniqueKeysWithValues: list.map { (VoiceLockProfileStore.deviceKey(for: $0.enrolledDeviceUID), $0) })
    }

    func testAnUnknownMicrophoneUsesTheVoiceTaughtLast() {
        let known = profiles(
            profile("built-in", seconds: 12, updated: 1), profile("headset", seconds: 12, updated: 5),
            profile("camera", seconds: 4, updated: 9)
        )
        for key in ["studio", "camera", VoiceLockProfileStore.defaultDeviceKey] {
            XCTAssertEqual(VoiceLockReference.choose(from: known, key: key)?.enrolledDeviceUID, "headset", key)
        }
    }
}

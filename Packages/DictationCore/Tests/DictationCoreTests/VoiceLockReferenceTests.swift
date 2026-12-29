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

    func testTheVoiceTaughtHereComesFirst() {
        let known = profiles(profile("built-in", seconds: 12), profile("headset", seconds: 14, updated: 9))
        XCTAssertEqual(VoiceLockReference.choose(from: known, key: "built-in")?.enrolledDeviceUID, "built-in")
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

    func testThereIsNothingToCompareWithBeforeAVoiceIsKnown() {
        XCTAssertNil(VoiceLockReference.choose(from: [:], key: "built-in"))
        XCTAssertNil(VoiceLockReference.choose(from: profiles(profile("built-in", seconds: 11)), key: "built-in"))
    }

    /// "Read the lines again" replaces the voice everywhere: the Mac may have a new owner,
    /// and an old voice must not stay behind on a microphone that is unplugged.
    func testAVoiceTaughtAgainIsTheOnlyOneLeft() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "voice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VoiceLockProfileStore(fileURL: folder.appending(path: "voice.json"))
        try store.save(profile("built-in", seconds: 12, updated: 1))
        try store.save(profile("headset", seconds: 14, updated: 2))
        try store.replaceAll(with: profile("camera", seconds: 13, updated: 3))
        XCTAssertEqual(Set(store.loadAll().keys), ["camera"])
        XCTAssertEqual(store.load()?.enrolledSeconds, 13)
    }
}

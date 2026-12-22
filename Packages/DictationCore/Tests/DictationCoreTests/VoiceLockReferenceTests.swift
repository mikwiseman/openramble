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

    private let clean = VoiceLockAudioStats(
        rmsDBFS: -24, voicingRatio: 0.95, spectralFlatness: 0.05, voicedSeconds: 4
    )

    func testTheVoiceTaughtHereComesFirst() throws {
        let known = profiles(profile("built-in", seconds: 12), profile("headset", seconds: 14, updated: 9))
        let reference = try XCTUnwrap(VoiceLockReference.choose(from: known, key: "built-in"))
        XCTAssertEqual(reference.profile.enrolledDeviceUID, "built-in")
        XCTAssertFalse(reference.isFromAnotherMicrophone)
    }

    func testAnUnknownMicrophoneUsesTheLatestVoiceKnownElsewhere() throws {
        let known = profiles(
            profile("built-in", seconds: 12, updated: 1), profile("headset", seconds: 12, updated: 5),
            profile("camera", seconds: 4, updated: 9)
        )
        for key in ["studio", "camera", VoiceLockProfileStore.defaultDeviceKey] {
            let reference = try XCTUnwrap(VoiceLockReference.choose(from: known, key: key))
            XCTAssertEqual(reference.profile.enrolledDeviceUID, "headset", key)
            XCTAssertTrue(reference.isFromAnotherMicrophone, key)
        }
    }

    func testThereIsNothingToCompareWithBeforeAVoiceIsKnown() {
        XCTAssertNil(VoiceLockReference.choose(from: [:], key: "built-in"))
        XCTAssertNil(VoiceLockReference.choose(from: profiles(profile("built-in", seconds: 11)), key: "built-in"))
    }

    /// Measured on 189 speakers over four microphones: 40 % of a person's own
    /// takes reach this, and 0.5 % of somebody else's.
    func testOnlyAClearMatchTeachesTheNewMicrophone() {
        let elsewhere = VoiceLockReference(profile: profile("built-in", seconds: 12), isFromAnotherMicrophone: true)
        let here = VoiceLockReference(profile: profile("built-in", seconds: 12), isFromAnotherMicrophone: false)
        let gate = VoiceLockGate()
        let matched = VoiceLockWordFilterResult.passThrough(.speakerMatched)
        XCTAssertTrue(elsewhere.teaches("headset", matched, likeness: 0.50, stats: clean, gate: gate))
        XCTAssertFalse(elsewhere.teaches("headset", matched, likeness: 0.49, stats: clean, gate: gate))
        XCTAssertFalse(elsewhere.teaches("headset", matched, likeness: nil, stats: clean, gate: gate))
        XCTAssertFalse(elsewhere.teaches("headset", matched, likeness: .nan, stats: clean, gate: gate))
        XCTAssertFalse(elsewhere.teaches("headset", .keepSubset(keptIndices: [0]), likeness: 0.9, stats: clean, gate: gate))
        XCTAssertFalse(elsewhere.teaches("headset", .passThrough(.tooShort), likeness: 0.9, stats: clean, gate: gate))
        XCTAssertFalse(elsewhere.teaches(nil, matched, likeness: 0.9, stats: clean, gate: gate), "which microphone?")
        XCTAssertFalse(here.teaches("built-in", matched, likeness: 0.9, stats: clean, gate: gate))
        let short = VoiceLockAudioStats(
            rmsDBFS: -24, voicingRatio: 0.95, spectralFlatness: 0.05, voicedSeconds: 0.8
        )
        XCTAssertFalse(elsewhere.teaches("headset", matched, likeness: 0.9, stats: short, gate: gate))
    }
}

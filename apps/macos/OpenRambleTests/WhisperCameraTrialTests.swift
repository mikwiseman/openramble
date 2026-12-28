import DictationCore
import XCTest

/// Synthetic marks only. No settings, user enrollment or camera access.
final class WhisperCameraTrialTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 12_345)

    private func sample() -> VoiceLockProfile {
        var voice = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        voice[0] = 1
        var whisper = voice
        whisper[0] = 0.8
        whisper[1] = 0.6
        return VoiceLockProfile(
            embedding: voice, enrolledSeconds: 15, sampleCount: 1, enrolledDeviceUID: "mic",
            updatedAt: date, prototypes: [
                .init(slot: .anchorClean, embedding: voice, voicedSeconds: 15, rmsDBFS: -28,
                      immutable: true, updatedAt: date),
                .init(slot: .whispered, embedding: whisper, voicedSeconds: 12, rmsDBFS: -44,
                      immutable: false, updatedAt: date)
            ]
        )
    }

    func testNormalBuildNeverActivatesByEnvironment() {
        #if !RAMBLE_WHISPER_EYES_TRIAL || !arch(arm64)
        XCTAssertFalse(WhisperCameraTrial.requested)
        XCTAssertFalse(WhisperCameraTrial.mode.separates)
        #endif
    }

    func testSeparationNeedsItsOwnExactPrivateOption() {
        let base = "RAMBLE_WHISPER_CAMERA_PROFILE", extra = "RAMBLE_WHISPER_SEPARATION"
        XCTAssertEqual(WhisperCameraTrial.selected(in: [:]), .off)
        XCTAssertEqual(WhisperCameraTrial.selected(in: [extra: "strict"]), .off)
        XCTAssertEqual(WhisperCameraTrial.selected(in: [base: "installed-145"]), .original)
        XCTAssertEqual(WhisperCameraTrial.selected(in: [base: "installed-145", extra: "paired"]), .paired)
        XCTAssertEqual(WhisperCameraTrial.selected(in: [base: "installed-145", extra: "strict"]), .strict)
        XCTAssertEqual(WhisperCameraTrial.selected(in: [base: "installed-145", extra: "strict "]), .off)
        XCTAssertEqual(WhisperCameraTrial.selected(in: [base: "unverified", extra: "paired"]), .off)
    }

    func testRecoveryRequiresAllThreePrivateOptions() {
        let base = "RAMBLE_WHISPER_CAMERA_PROFILE", choice = "RAMBLE_WHISPER_SEPARATION"
        let key = "RAMBLE_WHISPER_RECOVERY"
        let trial = [base: "installed-145", choice: "strict", key: "1"]
        XCTAssertTrue(WhisperCameraTrial.recoverySelected(in: trial))
        for field in trial.keys {
            var incomplete = trial
            incomplete[field] = nil
            XCTAssertFalse(WhisperCameraTrial.recoverySelected(in: incomplete))
        }
        for (field, value) in [(base, "unknown"), (choice, "paired"), (key, "true"), (key, "1 "), (key, "0")] {
            var wrong = trial
            wrong[field] = value
            XCTAssertFalse(WhisperCameraTrial.recoverySelected(in: wrong))
        }
        #if !RAMBLE_WHISPER_EYES_TRIAL || !arch(arm64)
        XCTAssertFalse(WhisperCameraTrial.recoveryRequested)
        #endif
    }

    func testBothMarksMustBelongToThisMicrophone() throws {
        let profile = sample()
        let lesson = try XCTUnwrap(WhisperCameraTrial(device: "mic", profile: profile))
        XCTAssertNil(WhisperCameraTrial(device: "mic", profile: nil))
        XCTAssertNil(WhisperCameraTrial(device: "other", profile: profile))
        XCTAssertNil(WhisperCameraTrial(device: nil, profile: profile))
        var replacement = profile
        replacement.prototypes[1].updatedAt = date.addingTimeInterval(1)
        XCTAssertNotEqual(WhisperCameraTrial(device: "mic", profile: replacement), lesson)
        var bilingual = profile
        bilingual.prototypes.append(.init(
            slot: .altStyle, embedding: profile.embedding, voicedSeconds: 10,
            rmsDBFS: -29, immutable: false, updatedAt: date
        ))
        XCTAssertNotNil(WhisperCameraTrial(device: "mic", profile: bilingual))
        XCTAssertTrue(bilingual.hasOtherLanguageMark)
    }

    func testAWeakOrMalformedLessonCannotActivateTheTrial() {
        func reject(_ change: (inout VoiceLockProfile) -> Void, line: UInt = #line) {
            var profile = sample()
            change(&profile)
            XCTAssertNil(WhisperCameraTrial(device: "mic", profile: profile), line: line)
        }
        reject { $0.prototypes = [] }
        reject { $0.prototypes.removeFirst() }
        reject { $0.prototypes.removeLast() }
        reject { $0.enrolledSeconds = 1 }
        reject { $0.prototypes[0].immutable = false }
        reject { $0.prototypes[1].voicedSeconds = 11.99 }
        reject { $0.prototypes[1].kind = .spoken }
        reject { $0.prototypes[1].handicap = 0 }
        reject { $0.prototypes[1].embedding = $0.prototypes[0].embedding }
        reject { $0.prototypes[1].embedding[0] = .nan }
        reject { $0.prototypes[1].embedding = Array(repeating: 0, count: 256) }
        reject { $0.prototypes[1].embedding.removeLast() }
    }
}

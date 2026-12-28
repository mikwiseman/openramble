import XCTest
@testable import DictationCore

final class OthersOnlyTests: XCTestCase {
    private func steps(_ count: Int, like likeness: Float, voiced: Bool = true) -> [WhisperMode.Step] {
        Array(repeating: WhisperMode.Step(
            spokenLong: likeness, whisperedLong: likeness / 2, loudness: 0, isVoiced: voiced
        ), count: count)
    }

    private func holds(_ steps: [WhisperMode.Step], _ samples: [Float], own: Double = -20) -> Bool {
        OthersOnly.holds(
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps), samples: samples, own: own,
            isEnglish: false
        )
    }

    /// `decibels` under full scale, for as many steps.
    private func sound(_ count: Int, _ decibels: Double) -> [Float] {
        [Float](repeating: Float(pow(10, decibels / 20)), count: count * 1_280)
    }

    func testOnlyOthersAreHardlyLikeThePersonAndFarSofter() {
        XCTAssertTrue(holds(steps(80, like: 0.2), sound(80, -40)))
        XCTAssertFalse(holds(steps(80, like: 0.23), sound(80, -40)),
                       "somebody a little like them may be them, whispering")
        XCTAssertFalse(holds(steps(80, like: 0.2), sound(80, -31.5)),
                       "beside a louder stranger the person is hardly like themselves, but not soft")
        XCTAssertTrue(holds(steps(80, like: 0.2), sound(80, -32.5)))
    }

    func testAWhisperIsLikeTheirWhisperedMark() {
        let whisper = Array(repeating: WhisperMode.Step(
            spokenLong: 0.05, whisperedLong: 0.5, loudness: 0, isVoiced: true
        ), count: 80)
        XCTAssertFalse(holds(whisper, sound(80, -45)))
    }

    func testTheirQuarterIsAskedAndNotTheOthersOnesAroundIt() {
        // Two seconds of the person, as loud as in the lesson, in eight of others.
        let take = steps(75, like: 0.1) + steps(25, like: 0.2)
        XCTAssertFalse(holds(take, sound(75, -45) + sound(25, -20)))
        XCTAssertTrue(holds(take, sound(75, -20) + sound(25, -45)))
    }

    func testWithTooLittleToGoByNobodyIsLeftOut() {
        XCTAssertFalse(holds(steps(49, like: 0.2), sound(49, -40)))
        XCTAssertFalse(holds(steps(49, like: 0.2) + steps(200, like: 0, voiced: false), sound(249, -40)), "silence is no voice")
        XCTAssertTrue(holds(steps(50, like: 0.2), sound(50, -40)))
        XCTAssertFalse(holds([], []))
        XCTAssertFalse(holds(steps(80, like: .nan), sound(80, -40)))
        XCTAssertFalse(holds(steps(80, like: 0.2), sound(80, -40), own: .nan))
        XCTAssertFalse(holds(steps(80, like: 0.2), []))
    }

    func testWithTheOrdinaryMarkAloneOnlyEnglishWordsAreLeftOutAndLater() {
        func holds(like likeness: Float, _ decibels: Double = -40, voiced: Int = 80, isEnglish: Bool = true) -> Bool {
            let rows: [Float] = (0..<80).flatMap { [0.9, likeness, 0.9, $0 < voiced ? 1 : 0] }
            return OthersOnly.holds(
                LeadingEarSource.Voice(mark: [], lock: rows), samples: sound(80, decibels), own: -20,
                isEnglish: isEnglish
            )
        }
        XCTAssertTrue(holds(like: 0.17))
        XCTAssertFalse(holds(like: 0.19), "a whisper may be so little like the ordinary voice")
        XCTAssertFalse(holds(like: 0.17, isEnglish: false), "a Russian whisper has words there")
        XCTAssertFalse(holds(like: 0.17, -31.5))
        XCTAssertFalse(holds(like: 0.17, voiced: 49))
    }

    // MARK: - What the loudness is compared with

    private func profile(on microphone: String?, level: Double?) -> VoiceLockProfile {
        var voice = [Float](repeating: 0, count: 256)
        voice[0] = 1
        var profile = VoiceLockProfile(
            embedding: voice, enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: microphone,
            prototypes: [VoiceLockPrototype(
                slot: .anchorClean, embedding: voice, voicedSeconds: 12, rmsDBFS: -21, immutable: true
            )]
        )
        profile.keepInputLevel(level)
        return profile
    }

    func testTheLessonIsComparedOnlyWithItsOwnInput() {
        let taught = profile(on: "mac", level: -6)
        XCTAssertEqual(taught.lessonLoudness(on: "mac", level: -6), -21)
        XCTAssertEqual(taught.lessonLoudness(on: "mac", level: -3), -21)
        XCTAssertNil(taught.lessonLoudness(on: "mac", level: -10), "turned down since")
        XCTAssertNil(taught.lessonLoudness(on: "mac", level: 0), "turned up since")
        XCTAssertNil(taught.lessonLoudness(on: "mac", level: nil))
        XCTAssertNil(taught.lessonLoudness(on: "headset", level: -6))
        XCTAssertNil(taught.lessonLoudness(on: nil, level: -6))
        XCTAssertNil(profile(on: "mac", level: nil).lessonLoudness(on: "mac", level: -6), "taught before it was kept")
        XCTAssertNil(profile(on: nil, level: -6).lessonLoudness(on: nil, level: -6))
    }

    func testTheInputLevelStaysWithTheVoice() throws {
        let taught = profile(on: "mac", level: -6)
        let read = try JSONDecoder().decode(VoiceLockProfile.self, from: JSONEncoder().encode(taught))
        XCTAssertEqual(read.lessonLoudness(on: "mac", level: -6), -21)

        // A voice kept by an earlier version is read as before, and says nothing here.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(taught)) as? [String: Any])
        var marks = try XCTUnwrap(old["prototypes"] as? [[String: Any]])
        XCTAssertNotNil(marks[0].removeValue(forKey: "inputDecibels"))
        old["prototypes"] = marks
        let earlier = try JSONDecoder().decode(
            VoiceLockProfile.self, from: JSONSerialization.data(withJSONObject: old)
        )
        XCTAssertEqual(earlier.prototypes[0].rmsDBFS, -21)
        XCTAssertNil(earlier.lessonLoudness(on: "mac", level: -6))
    }
}

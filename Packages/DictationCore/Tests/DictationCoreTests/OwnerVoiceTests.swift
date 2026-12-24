import XCTest
@testable import DictationCore

final class OwnerVoiceTests: XCTestCase {
    private let clean = VoiceLockAudioStats(
        rmsDBFS: -22, voicingRatio: 11.5, spectralFlatness: 0.06, voicedSeconds: 5
    )

    /// A voice points in a direction of its own; every take of it leans a
    /// little to another side.
    private func take(_ person: Int, _ lean: Int, by amount: Float = 0.4, stats: VoiceLockAudioStats? = nil) -> OwnerVoiceTake {
        var voice = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        voice[person] = 1
        voice[100 + lean] = amount
        return OwnerVoiceTake(embedding: voice, stats: stats ?? clean)
    }

    private func likeness(_ profile: VoiceLockProfile, to person: Int) -> Float {
        var voice = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        voice[person] = 1
        return SpeakerClustering.cosineSimilarity(profile.embedding, voice)
    }

    /// Every fourth dictation on this computer is somebody else's.
    private var lentOut: [OwnerVoiceTake] {
        (0..<20).map { $0 % 4 == 3 ? take(1, $0) : take(0, $0) }
    }

    func testTheVoiceOfMostTakesIsLearned() throws {
        let profile = try XCTUnwrap(OwnerVoice.profile(from: lentOut, deviceUID: "mic"))
        XCTAssertTrue(profile.isReady(requiredSeconds: VoiceLockGate.defaultRequiredEnrolledSeconds))
        XCTAssertGreaterThan(likeness(profile, to: 0), 0.9)
        XCTAssertLessThan(likeness(profile, to: 1), 0.1)
        XCTAssertEqual(profile.enrolledDeviceUID, "mic")
        XCTAssertEqual(profile.sampleCount, 3)
        XCTAssertEqual(profile.effectivePrototypes.first?.slot, .anchorClean)
    }

    /// The first take of all may be a guest's.
    func testAGuestWhoSpokeLastIsNotTheOwner() throws {
        let takes = [take(1, 0), take(1, 1)] + (2..<14).map { take(0, $0) }
        let profile = try XCTUnwrap(OwnerVoice.profile(from: takes, deviceUID: nil))
        XCTAssertGreaterThan(likeness(profile, to: 0), 0.9)
    }

    func testTwoPeopleWhoShareAComputerTeachNothing() {
        // Nine and nine: nobody is most of the takes that are needed.
        let takes = (0..<18).map { take($0 % 2, $0) }
        XCTAssertNil(OwnerVoice.profile(from: takes, deviceUID: nil))
    }

    /// Ten and ten: each would be enough alone, and whoever spoke last must not
    /// win for that.
    func testTwoPeopleWhoDictateAsOftenAsEachOtherTeachNothing() {
        for last in [0, 1] {
            let takes = (0..<20).map { take(($0 + last) % 2, $0) }
            XCTAssertNil(OwnerVoice.profile(from: takes, deviceUID: nil))
            let inTurn = (0..<20).map { take($0 < 10 ? last : 1 - last, $0) }
            XCTAssertNil(OwnerVoice.profile(from: inTurn, deviceUID: nil))
        }
    }

    /// Eleven of twenty are most of them.
    func testOneTakeMoreThanTheOtherIsEnough() throws {
        let takes = (0..<9).map { take(1, $0) } + (9..<20).map { take(0, $0) }
        let profile = try XCTUnwrap(OwnerVoice.profile(from: takes, deviceUID: nil))
        XCTAssertGreaterThan(likeness(profile, to: 0), 0.9)
    }

    func testAFewTakesTeachNothing() {
        XCTAssertNil(OwnerVoice.profile(from: (0..<9).map { take(0, $0) }, deviceUID: nil))
        XCTAssertNil(OwnerVoice.profile(from: [], deviceUID: nil))
    }

    func testWhisperedQuietAndShortTakesDoNotCount() {
        let quiet = VoiceLockAudioStats(rmsDBFS: -52, voicingRatio: 12, spectralFlatness: 0.05, voicedSeconds: 5)
        let short = VoiceLockAudioStats(rmsDBFS: -22, voicingRatio: 12, spectralFlatness: 0.05, voicedSeconds: 1)
        let takes = (0..<9).map { take(0, $0) }
            + [take(0, 10, stats: quiet), take(0, 11, stats: short), OwnerVoiceTake(embedding: [], stats: clean)]
        XCTAssertNil(OwnerVoice.profile(from: takes, deviceUID: nil))
    }

    /// Three takes of two seconds are not twelve: more of them teach.
    func testShortTakesTeachUntilTheyAreLongEnoughTogether() throws {
        let two = VoiceLockAudioStats(rmsDBFS: -22, voicingRatio: 11.5, spectralFlatness: 0.06, voicedSeconds: 2)
        let profile = try XCTUnwrap(OwnerVoice.profile(from: (0..<12).map { take(0, $0, stats: two) }, deviceUID: nil))
        XCTAssertEqual(profile.sampleCount, 6)
        XCTAssertEqual(profile.enrolledSeconds, 12, accuracy: 1e-9)
    }

    /// The take that sounds least like the rest does not teach.
    func testTheMostTypicalTakesTeach() throws {
        let odd = take(0, 50, by: 1.2)
        let takes = [odd] + (1..<12).map { take(0, $0) }
        let profile = try XCTUnwrap(OwnerVoice.profile(from: takes, deviceUID: nil))
        XCTAssertEqual(profile.embedding[150], 0)
    }

    func testOnlyTheNewestAreLookedAt() {
        let takes = (0..<20).map { take($0 % 3, $0) } + (20..<60).map { take(0, $0) }
        XCTAssertNil(OwnerVoice.profile(from: takes, deviceUID: nil))
    }
}

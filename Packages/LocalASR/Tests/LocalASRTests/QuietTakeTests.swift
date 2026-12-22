import XCTest
@testable import LocalASR

final class QuietTakeTests: XCTestCase {
    private func voice(_ seconds: Double, at dbfs: Float) -> [Float] {
        let peak = pow(10, dbfs / 20) * Float(2).squareRoot()
        return (0..<Int(seconds * 16_000)).map { peak * sin(Float($0) * 0.08) }
    }

    /// A second of a quiet room, the voice, and the room again.
    private func said(_ seconds: Double, at dbfs: Float, room: Float = -80) -> [Float] {
        voice(1, at: room) + voice(seconds, at: dbfs) + voice(1, at: room)
    }

    private func level(_ samples: [Float]) -> Float {
        let middle = samples[(samples.count * 2 / 5)..<(samples.count * 3 / 5)]
        return 10 * log10(middle.reduce(0) { $0 + $1 * $1 } / Float(middle.count))
    }

    func testAWhisperIsRaisedByItself() {
        let take = QuietTake()
        XCTAssertEqual(level(take.raised(said(2, at: -50))), -30, accuracy: 0.5)
    }

    func testAnOrdinaryVoiceReachesTheEngineAsItWasHeard() {
        let take = QuietTake()
        let ordinary = said(2, at: -26)
        XCTAssertEqual(take.raised(ordinary), ordinary)
    }

    /// Between two sentences of the person, someone across the room talks. That
    /// piece is quiet, and it is not a whisper of the person.
    func testAFarVoiceInAPauseIsNotRaised() {
        let take = QuietTake()
        _ = take.raised(said(2, at: -26))
        let far = said(2, at: -50)
        XCTAssertEqual(take.raised(far), far)
    }

    /// Every piece of a whispered take is raised by no more than its loudest
    /// piece needs, so that quiet and quieter keep their distance.
    func testTheLoudestPieceSetsTheMeasure() {
        let take = QuietTake()
        XCTAssertEqual(level(take.raised(said(2, at: -45))), -30, accuracy: 0.5)
        XCTAssertEqual(level(take.raised(said(2, at: -55))), -40, accuracy: 0.5)
    }

    /// A look at a running take ends wherever the clock says, and may hear a
    /// loud moment the take will hear in another piece. The take must not know.
    func testALookIsRaisedAndNotRemembered() {
        let take = QuietTake()
        XCTAssertEqual(level(take.raisedForALook(said(2, at: -50))), -30, accuracy: 0.5)
        _ = take.raisedForALook(said(2, at: -26))
        XCTAssertEqual(level(take.raised(said(2, at: -50))), -30, accuracy: 0.5, "as if nobody had looked")
        _ = take.raised(said(2, at: -26))
        let far = said(2, at: -50)
        XCTAssertEqual(take.raisedForALook(far), far, "a look knows how loud the take has been")
    }

    func testTheNextTakeStartsAnew() {
        let take = QuietTake()
        _ = take.raised(said(2, at: -26))
        take.begin()
        XCTAssertEqual(level(take.raised(said(2, at: -50))), -30, accuracy: 0.5)
    }

    func testSilenceAndNothingAreLeftAlone() {
        let take = QuietTake()
        let silence = [Float](repeating: 0, count: 16_000)
        XCTAssertEqual(take.raised(silence), silence)
        XCTAssertEqual(take.raised([]), [])
        XCTAssertEqual(take.gain([Float](repeating: .nan, count: 16_000)), 1)
    }

    private static func amplitude(_ dbfs: Float) -> Float { pow(10, dbfs / 20) }

    private func syntheticSpeech(_ seconds: Double, at dbfs: Float, seed: UInt32 = 7, swing: Float = 0.35) -> [Float] {
        let level = Self.amplitude(dbfs) * Float(3).squareRoot()
        var frameState = seed &* 2_654_435_761 &+ 1
        var noise = seed &* 747_796_405 &+ 2_891_336_453
        var loudness: Float = 1
        return (0..<Int(seconds * 16_000)).map { index in
            if index % 320 == 0 {
                frameState = frameState &* 1_664_525 &+ 1_013_904_223
                loudness = 1 - swing + 2 * swing * Float(frameState >> 8) / Float(1 << 24)
            }
            noise = noise &* 1_664_525 &+ 1_013_904_223
            return level * loudness * (Float(noise >> 8) / Float(1 << 23) - 1)
        }
    }

    private func silence(_ seconds: Double, floorDBFS: Float) -> [Float] {
        syntheticSpeech(seconds, at: floorDBFS, seed: 99, swing: 0.05)
    }

    /// `core/ramble-audio/src/quiet.rs` pins the same gains for the same audio, so
    /// the Mac and iPhone cannot drift from Windows, Linux and Android.
    func testTheGainsAreTheOnesTheOtherPlatformsUse() {
        for (voice, room, gain) in [
            (-37, -82, 1), (-40, -82, 3.194_080_8), (-56, -82, 20.153_284),
            (-68, -90, 31.622_776), (-50, -58, 6.490_845_7), (-44, -45, 1.693_812_1),
        ] as [(Float, Float, Float)] {
            let clip = silence(0.6, floorDBFS: room) + syntheticSpeech(2, at: voice) + silence(0.6, floorDBFS: room)
            XCTAssertEqual(QuietTake().gain(clip), gain, accuracy: 1e-3 * gain, "\(voice) in \(room)")
        }
    }

    func testACoughInAWhisperStaysUnderFullScale() {
        var clip = silence(0.6, floorDBFS: -82) + syntheticSpeech(2, at: -56) + silence(0.6, floorDBFS: -82)
        clip[Int(1.2 * 16_000)] = -0.15
        let heard = QuietTake().raised(clip)
        XCTAssertEqual(heard.count, clip.count)
        XCTAssertEqual(heard.min() ?? 0, -QuietTake.ceiling, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(heard.min() ?? 0, -QuietTake.ceiling)
    }

    func testALoudRoomIsLeftAlone() {
        let clip = silence(0.8, floorDBFS: -40) + syntheticSpeech(2, at: -38.5) + silence(0.8, floorDBFS: -40)
        XCTAssertEqual(QuietTake().raised(clip), clip)
    }
}

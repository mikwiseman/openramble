import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// The two level rules the engine's input passes through, on synthetic audio
/// whose level is known: `QuietSpeech` raises a quiet piece, `StretchLevels`
/// brings the stretches between pauses inside a piece to one level.
final class SpeechLevelTests: XCTestCase {
    // MARK: - Audio of a known level

    private static func amplitude(_ dbfs: Float) -> Float { pow(10, dbfs / 20) }
    private static func dbfs(_ amplitude: Float) -> Float { 20 * log10(amplitude) }

    /// Speech-like noise at `dbfs` RMS: its 20 ms frames swing by up to ±`swing`
    /// around the level, as syllables do, and never fall silent.
    private func speech(_ seconds: Double, at dbfs: Float, seed: UInt32 = 1, swing: Float = 0.4) -> [Float] {
        let level = Self.amplitude(dbfs) * Float(3).squareRoot() // uniform noise in ±1 has an RMS of 1/√3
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

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * 16_000))
    }

    /// The RMS of a stretch of samples, in dBFS.
    private func rms(_ samples: ArraySlice<Float>) -> Float {
        Self.dbfs((samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot())
    }

    private func seconds(_ from: Double, _ to: Double) -> Range<Int> {
        Int(from * 16_000)..<Int(to * 16_000)
    }

    // MARK: - QuietSpeech

    func testSpeechAtAnOrdinaryLevelPassesThroughUntouched() {
        for level: Float in [-20, -40, -60, -68] {
            let piece = silence(1) + speech(8, at: level) + silence(1)
            XCTAssertEqual(QuietSpeech.gain(piece), 1, "\(level) dBFS")
            XCTAssertEqual(QuietSpeech.raised(piece), piece, "\(level) dBFS")
        }
    }

    /// Under −70 dBFS the model loses words; the piece is raised so its
    /// speech sits at −50 dBFS, where the model reads it best.
    func testQuietSpeechIsRaisedToMinusFiftyDecibels() {
        for level: Float in [-72, -80, -88] {
            let piece = silence(1) + speech(8, at: level) + silence(1)
            let raised = QuietSpeech.raised(piece)
            XCTAssertEqual(Self.dbfs(QuietSpeech.gain(piece)), -50 - level, accuracy: 0.5, "\(level) dBFS")
            XCTAssertEqual(rms(raised[seconds(1, 9)]), -50, accuracy: 0.5, "\(level) dBFS")
        }
    }

    func testTheGainIsAtMostFortyDecibels() {
        let piece = silence(1) + speech(8, at: -93, swing: 0.1) + silence(1)
        XCTAssertEqual(QuietSpeech.gain(piece), 100)
    }

    /// Raising a piece with no speech in it would only make noise loud
    /// enough to be heard as words.
    func testAPieceWithoutSpeechIsNeverRaised() {
        let pieces: [String: [Float]] = [
            "digital silence": silence(10),
            "steady noise at -80 dBFS": speech(10, at: -80, swing: 0.05),
            "steady noise at -95 dBFS": speech(10, at: -95, swing: 0.05),
            "a click in silence": silence(5) + speech(0.06, at: -75) + silence(5),
            "nothing at all": [],
        ]
        for (name, piece) in pieces {
            XCTAssertEqual(QuietSpeech.gain(piece), 1, name)
            XCTAssertEqual(QuietSpeech.raised(piece), piece, name)
        }
    }

    // MARK: - StretchLevels

    func testOneVoiceAtOneLevelIsLeftAlone() {
        let piece = silence(2) + speech(6, at: -40, seed: 1) + silence(0.5) + speech(6, at: -46, seed: 2) + silence(1)
        XCTAssertEqual(StretchLevels.levelled(piece), piece)
    }

    /// The case that drops English: a quieter recording after a pause. It is
    /// raised to the louder one, and the louder one is not touched.
    func testAQuieterStretchAfterAPauseIsBroughtToTheLouderOnesLevel() {
        let loud = speech(6, at: -37, seed: 1)
        let quiet = speech(6, at: -53, seed: 2)
        for (first, second, name) in [(loud, quiet, "quiet second"), (quiet, loud, "quiet first")] {
            let piece = silence(2) + first + silence(0.5) + second + silence(1)
            let levelled = StretchLevels.levelled(piece)
            XCTAssertEqual(levelled.count, piece.count, name)
            XCTAssertEqual(rms(levelled[seconds(2, 8)]), -37, accuracy: 0.5, name)
            XCTAssertEqual(rms(levelled[seconds(8.5, 14.5)]), -37, accuracy: 0.5, name)
            let louder = first == loud ? seconds(2, 8) : seconds(8.5, 14.5)
            XCTAssertEqual(Array(levelled[louder]), Array(piece[louder]), "the louder stretch is untouched: \(name)")
        }
    }

    /// A breath or a cough after the speech is not a stretch to bring up.
    func testAShortQuietSoundIsNotAStretch() {
        let piece = silence(2) + speech(6, at: -37) + silence(0.5) + speech(0.6, at: -60, seed: 2) + silence(2)
        XCTAssertEqual(StretchLevels.levelled(piece), piece)
    }

    /// Speech that only dips for a moment is one stretch, whatever its levels.
    func testAPauseShorterThanAThirdOfASecondDoesNotSeparate() {
        let piece = silence(2) + speech(6, at: -37) + silence(0.2) + speech(6, at: -53, seed: 2) + silence(1)
        XCTAssertEqual(StretchLevels.levelled(piece), piece)
    }

    func testAStretchIsRaisedByAtMostFortyDecibels() {
        let piece = silence(2) + speech(6, at: -20) + silence(0.5) + speech(6, at: -75, seed: 2) + silence(1)
        let levelled = StretchLevels.levelled(piece)
        XCTAssertEqual(rms(levelled[seconds(8.5, 14.5)]) - rms(piece[seconds(8.5, 14.5)]), 40, accuracy: 0.01)
    }

    /// The gain holds over each stretch and slides across the pause between
    /// them, so the engine hears no step.
    func testTheGainSlidesAcrossThePause() {
        let hum = speech(14.5, at: -90, seed: 9, swing: 0.02) // a quiet room under everything
        var piece = silence(2) + speech(6, at: -37) + silence(0.5) + speech(6, at: -53, seed: 2)
        piece = zip(piece, hum).map(+)
        let levelled = StretchLevels.levelled(piece)
        let gains = zip(levelled, piece).map { $1 == 0 ? 1 : $0 / $1 }
        let pause = seconds(8, 8.5)
        XCTAssertEqual(gains[pause.lowerBound - 1], 1, accuracy: 0.01)
        XCTAssertEqual(Self.dbfs(gains[pause.upperBound + 16_000]), 16, accuracy: 0.6)
        let steps = zip(gains[pause], gains[pause].dropFirst()).map { abs($1 - $0) }
        XCTAssertLessThan(steps.max() ?? 0, 0.01, "no step inside the pause")
        XCTAssertTrue(zip(gains[pause], gains[pause].dropFirst()).allSatisfy { $1 >= $0 - 1e-4 }, "the gain only climbs")
    }

    /// The desktop's port (`core/ramble-audio/src/level.rs`) pins these same
    /// numbers for the same audio, so the two cannot drift apart unnoticed.
    func testTheNumbersTheDesktopPinsToo() {
        let quiet = silence(1) + speech(8, at: -80) + silence(1)
        XCTAssertEqual(QuietSpeech.gain(quiet), 31.126_837, accuracy: 31.126_837 * 1e-3)
        let piece = silence(2) + speech(6, at: -37, seed: 1) + silence(0.5) + speech(6, at: -53, seed: 2) + silence(1)
        let found = StretchLevels.stretches(Voicing(piece))
        XCTAssertEqual(found.map(\.frames), [100..<401, 425..<726])
        let gains = StretchLevels.gains(found)
        XCTAssertEqual(gains.count, 2)
        XCTAssertEqual(gains.first, 1)
        XCTAssertEqual(gains.last ?? 0, 6.348_821_6, accuracy: 6.348_821_6 * 1e-3)
    }

    // MARK: - The engine hears the levelled piece

    func testAQuietDictationReachesTheEngineRaised() async throws {
        let engine = StubEngine()
        let transcriber = LocalTranscriber(engine: engine)
        try await transcriber.prepare(modelDirectory: URL(fileURLWithPath: "/unused"))
        let piece = silence(1) + speech(8, at: -80) + silence(1)
        _ = try await transcriber.transcribe(samples: piece)
        let received = await engine.receivedBatches
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(rms(received[0][seconds(1, 9)]), -50, accuracy: 0.5)
    }

    func testAnOrdinaryDictationReachesTheEngineAsRecorded() async throws {
        let engine = StubEngine()
        let transcriber = LocalTranscriber(engine: engine)
        try await transcriber.prepare(modelDirectory: URL(fileURLWithPath: "/unused"))
        let piece = silence(1) + speech(8, at: -30) + silence(1)
        _ = try await transcriber.transcribe(samples: piece)
        let received = await engine.receivedBatches
        XCTAssertEqual(received, [piece])
    }
}

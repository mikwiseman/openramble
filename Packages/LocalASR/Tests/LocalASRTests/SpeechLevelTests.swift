import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// The level rule the engine's input passes through, on synthetic audio
/// whose level is known: `QuietSpeech` raises a quiet piece while leaving
/// ordinary speech and quiet background pauses untouched.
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

    /// Long imported files may alternate loud and quiet speakers 20–40 dB apart;
    /// `levelledForFile` raises the quiet stretch while live dictation leaves it alone.
    func testFileImportRaisesQuieterSpeakerStretch() {
        let loud = speech(4, at: -20, seed: 1)
        let quiet = speech(4, at: -50, seed: 2)
        let piece = silence(1) + loud + silence(0.5) + quiet + silence(1)
        let out = LocalTranscriber.levelledForFile(piece)
        XCTAssertEqual(rms(out[seconds(1, 5)]), -20, accuracy: 1.0)
        XCTAssertEqual(rms(out[seconds(5.5, 9.5)]), -20, accuracy: 1.0)
    }
}

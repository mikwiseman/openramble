import DictationCore
import Foundation
import XCTest
@testable import LocalASR

final class VoiceLockCoreMLTests: XCTestCase {
    func testMissingSpeakerModelFailsOpenGracefully() async {
        let diarizer = CoreMLSpeakerDiarizer()
        let missingDir = URL.temporaryDirectory.appending(path: "missing-speaker-\(UUID().uuidString)", directoryHint: .isDirectory)
        let samples = [Float](repeating: 0.1, count: 16_000 * 3)
        let voiceprint = [Float](repeating: 1.0 / sqrt(256.0), count: 256)

        let embedding = await diarizer.voiceEmbedding(samples: samples, modelDirectory: missingDir)
        XCTAssertNil(embedding)

        let similarity = await diarizer.voiceSimilarity(
            samples: samples,
            against: voiceprint,
            modelDirectory: missingDir
        )
        XCTAssertNil(similarity)
    }

    func testShortAudioAndMalformedVoiceprintFailOpen() async {
        let diarizer = CoreMLSpeakerDiarizer()
        let modelDir = Self.installedSpeakerModelDirectory() ?? URL.temporaryDirectory
        let tooShort = [Float](repeating: 0.1, count: 1_000)

        let shortEmbedding = await diarizer.voiceEmbedding(samples: tooShort, modelDirectory: modelDir)
        XCTAssertNil(shortEmbedding)

        let samples = [Float](repeating: 0.1, count: 16_000 * 3)
        let wrongDim = await diarizer.voiceSimilarity(
            samples: samples,
            against: [1, 0, 0],
            modelDirectory: modelDir
        )
        XCTAssertNil(wrongDim)
    }

    func testInstalledWeSpeakerEmbeddingIsUnitNormAndAmplitudeInvariant() async throws {
        guard let modelDir = Self.installedSpeakerModelDirectory() else {
            throw XCTSkip("Optional wespeaker_v2.mlmodelc not installed on this machine")
        }

        let diarizer = CoreMLSpeakerDiarizer()
        let signal = Self.syntheticVoice(fundamentalHz: 155, durationSeconds: 3.5, amplitude: 0.20)
        let quietSignal = signal.map { $0 * 0.03 } // ~-30 dB quieter

        let emb = await diarizer.voiceEmbedding(samples: signal, modelDirectory: modelDir)
        guard let voiceprint = emb else {
            XCTFail("Expected 256-dim embedding from installed wespeaker_v2.mlmodelc")
            return
        }
        XCTAssertEqual(voiceprint.count, CoreMLSpeakerDiarizer.embeddingDimension)
        let norm = sqrt(voiceprint.reduce(Float(0)) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-3)

        let start = ContinuousClock.now
        let quietSims = await diarizer.voiceSimilarity(
            samples: quietSignal,
            against: voiceprint,
            modelDirectory: modelDir
        )
        let elapsed = start.duration(to: .now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15

        guard let quietSims else {
            XCTFail("Expected similarity tuple from installed wespeaker_v2.mlmodelc")
            return
        }
        // WeSpeaker CMVN is amplitude-invariant: -30 dB quiet copy matches strongly.
        XCTAssertGreaterThan(quietSims.whole, 0.85, "CMVN should keep -30 dB speech matched (elapsed \(Int(elapsedMs)) ms)")
        XCTAssertGreaterThanOrEqual(quietSims.maxSubWindow, quietSims.whole - 1e-4)
    }

    private static func installedSpeakerModelDirectory() -> URL? {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/OpenRamble/Models/speaker-diarization-coreml", directoryHint: .isDirectory)
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent == "wespeaker_v2.mlmodelc" {
            return url.deletingLastPathComponent()
        }
        return nil
    }

    private static func syntheticVoice(fundamentalHz: Double, durationSeconds: Double, amplitude: Float) -> [Float] {
        let sr = 16_000
        let count = Int(durationSeconds * Double(sr))
        var out = [Float](repeating: 0, count: count)
        let twoPi = 2.0 * Double.pi
        for i in 0..<count {
            let t = Double(i) / Double(sr)
            let vibrato = 1.0 + 0.02 * sin(twoPi * 5.0 * t)
            let f0 = fundamentalHz * vibrato
            let s = 0.55 * sin(twoPi * f0 * t)
                + 0.25 * sin(twoPi * f0 * 2.0 * t)
                + 0.12 * sin(twoPi * f0 * 3.0 * t)
                + 0.08 * sin(twoPi * f0 * 5.0 * t)
            out[i] = amplitude * Float(s)
        }
        return out
    }
}

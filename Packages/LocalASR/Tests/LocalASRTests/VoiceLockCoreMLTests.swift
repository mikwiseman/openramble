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

        let scan = await diarizer.voiceScan(
            samples: samples,
            against: voiceprint,
            modelDirectory: missingDir
        )
        XCTAssertNil(scan)
    }

    func testOreSpeakerEngineRejectsCorruptWeightsWithExactPinnedLength() async throws {
        let dir = URL.temporaryDirectory.appending(path: "corrupt-ore-speaker-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let weightsURL = dir.appending(path: "weight.bin", directoryHint: .notDirectory)
        try Data(count: OreSpeakerEngine.expectedWeightBytes).write(to: weightsURL)

        XCTAssertEqual(OreSpeakerEngine.weightFileURL(in: dir), weightsURL)

        let engine = OreSpeakerEngine()
        let samples = Self.syntheticVoice(fundamentalHz: 155, durationSeconds: 2.0, amplitude: 0.20)
        let voiceprint = [Float](repeating: 1.0 / sqrt(256.0), count: 256)

        let embedding = await engine.voiceEmbedding(samples: samples, modelDirectory: dir)
        XCTAssertNil(embedding, "corrupt weight.bin must fail SHA-256 verification cleanly")

        let scan = await engine.voiceScan(samples: samples, against: voiceprint, modelDirectory: dir)
        XCTAssertNil(scan, "corrupt weight.bin must fail open on dense scan")

        let fddt = await engine.buildFDDT(samples: samples, against: voiceprint, modelDirectory: dir)
        XCTAssertNil(fddt, "corrupt weight.bin must fail open on FDDT extraction")

        let protos = [voiceprint, voiceprint]
        let multiScan = await engine.voiceScan(samples: samples, againstPrototypes: protos, modelDirectory: dir)
        XCTAssertNil(multiScan, "corrupt weight.bin must fail open on multi-prototype scan")

        let multiFDDT = await engine.buildFDDT(samples: samples, againstPrototypes: protos, modelDirectory: dir)
        XCTAssertNil(multiFDDT, "corrupt weight.bin must fail open on multi-prototype FDDT")

        let emptyFDDT = await engine.buildFDDT(samples: samples, againstPrototypes: [], modelDirectory: dir)
        XCTAssertNil(emptyFDDT, "empty prototype list must fail open cleanly")

        let tooMany = Array(repeating: voiceprint, count: OreSpeakerEngine.maxPrototypes + 1)
        let overLimitFDDT = await engine.buildFDDT(samples: samples, againstPrototypes: tooMany, modelDirectory: dir)
        XCTAssertNil(overLimitFDDT, "prototype list exceeding maxPrototypes must fail open cleanly")

        let profile = VoiceLockProfile(
            embedding: voiceprint,
            enrolledSeconds: 14.0,
            sampleCount: 3,
            enrolledDeviceUID: "BuiltInMic",
            prototypes: [
                VoiceLockPrototype(
                    slot: .anchorClean,
                    embedding: voiceprint,
                    voicedSeconds: 14.0,
                    rmsDBFS: -22.0,
                    immutable: true
                ),
                VoiceLockPrototype(
                    slot: .quietClose,
                    embedding: voiceprint,
                    voicedSeconds: 2.5,
                    rmsDBFS: -34.0,
                    immutable: false
                ),
            ]
        )
        let cond = await OreAdapter.makeSpeakerConditioning(
            samples: samples,
            profile: profile,
            speakerEngine: engine,
            modelDirectory: dir
        )
        XCTAssertNil(cond, "corrupt weight.bin must fail open on profile conditioning")
    }

    func testSpeakerConditioningValidationAnd80msSlicing() {
        let validEmb = [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
        XCTAssertNil(SpeakerConditioning(ownerEmbedding: [1.0, 2.0]))
        XCTAssertNil(SpeakerConditioning(ownerEmbedding: validEmb, fddt: [0.5, 0.5, 0.0]))

        var fddt: [Float] = []
        for t in 0..<50 {
            fddt.append(contentsOf: [Float(t), 0.0, 0.0, 1.0])
        }
        guard let cond = SpeakerConditioning(ownerEmbedding: validEmb, fddt: fddt) else {
            return XCTFail("expected valid SpeakerConditioning")
        }
        XCTAssertEqual(cond.steps, 50)
        let sliced = cond.sliced(startSample: 10 * 1_280, endSample: 25 * 1_280)
        XCTAssertEqual(sliced.steps, 15)
        XCTAssertEqual(sliced.fddt.count, 60)
        XCTAssertEqual(sliced.fddt.first, 10.0)
        XCTAssertEqual(sliced.fddt[(sliced.steps - 1) * 4], 24.0)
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

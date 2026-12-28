import DictationCore
import Foundation
import ORE
import XCTest
@testable import LocalASR

@_silgen_name("ore_speaker_test_synthetic_open")
private func ore_speaker_test_synthetic_open(_ threads: Int32) -> OpaquePointer?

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

        let likeness = await diarizer.cleanerLikeness(
            samples: samples, againstPrototypes: [voiceprint], modelDirectory: missingDir
        )
        XCTAssertNil(likeness)
    }

    func testOreSpeakerEngineRejectsCorruptWeightsWithExactPinnedLength() async throws {
        let tempRoot = ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.temporaryDirectory
        let dir = tempRoot.appending(path: "corrupt-ore-speaker-\(UUID().uuidString)", directoryHint: .isDirectory)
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
        let cond = await engine.buildConditioning(
            samples: samples,
            profile: profile,
            modelDirectory: dir
        )
        XCTAssertNil(cond, "corrupt weight.bin must fail open on profile conditioning")
        XCTAssertEqual(OreSpeakerEngine.whisperedHandicap, 0.15)
        let scanProfile = await engine.voiceScan(samples: samples, profile: profile, modelDirectory: dir)
        XCTAssertNil(scanProfile, "corrupt weight.bin must fail open on profile voiceScan")
        let diarizer = CoreMLSpeakerDiarizer()
        let dScan = await diarizer.voiceScan(samples: samples, profile: profile, modelDirectory: dir)
        XCTAssertNil(dScan)
        let dSim = await diarizer.voiceSimilarity(samples: samples, profile: profile, modelDirectory: dir)
        XCTAssertNil(dSim)
    }

    /// Verifies from Swift that a 1-mark profile stays bit-for-bit identical
    /// through the multi-mark speaker FDDT path AND end-to-end through a real
    /// `voice.gguf` TS-FastConformer session on made-up audio, and that a
    /// 2-mark whispered profile applies the 0.15 handicap and loud-half print.
    func testOneMarkUnchangedWithVoiceGGUFAndSyntheticAudio() throws {
        let ggufPath = Self.voiceGGUFPath()
        guard let ggufPath else {
            throw XCTSkip("real/voice.gguf not available (set ORE_TEST_VOICE_GGUF)")
        }

        var openErr: UnsafePointer<CChar>?
        guard let model = ggufPath.withCString({ ore_model_open($0, &openErr) }) else {
            let msg = openErr.map { String(cString: $0) } ?? "unknown"
            XCTFail("ore_model_open failed: \(msg)")
            return
        }
        defer { ore_model_close(model) }
        XCTAssertEqual(ore_model_has_speaker_cond(model), 1)

        guard let session = ore_session_open(model, 2) else {
            XCTFail("ore_session_open failed")
            return
        }
        defer { ore_session_close(session) }
        ore_session_set_gpu_enabled(session, 0)
        ore_session_set_marks(session, 0)

        guard let spk = ore_speaker_test_synthetic_open(1) else {
            XCTFail("ore_speaker_test_synthetic_open failed")
            return
        }
        defer { ore_speaker_close(spk) }

        // With syllables: a steady tone is no voice to the engine, and both
        // comparisons below would be of zeros.
        let clip = Self.syntheticVoice(fundamentalHz: 145, durationSeconds: 2.5, amplitude: 0.25, syllables: true)
        let alt = Self.syntheticVoice(fundamentalHz: 250, durationSeconds: 2.5, amplitude: 0.22, syllables: true)
        let dim = OreSpeakerEngine.embeddingDimension
        var emb0 = [Float](repeating: 0, count: dim)
        var emb1 = [Float](repeating: 0, count: dim)
        XCTAssertEqual(clip.withUnsafeBufferPointer { buf in
            ore_speaker_embed(spk, buf.baseAddress, Int32(buf.count), 0, &emb0)
        }, ORE_OK)
        XCTAssertEqual(alt.withUnsafeBufferPointer { buf in
            ore_speaker_embed(spk, buf.baseAddress, Int32(buf.count), 0, &emb1)
        }, ORE_OK)

        let oneMark = VoiceLockProfile(embedding: emb0, enrolledSeconds: 12.0, sampleCount: 4, enrolledDeviceUID: "MicA")
        XCTAssertEqual(oneMark.prototypeEmbeddings.count, 1)
        XCTAssertEqual(oneMark.prototypeHandicaps, [0.0])

        let maxFrames: Int32 = 64
        var fddtLegacy = [Float](repeating: 0, count: Int(maxFrames) * 4)
        var fddtMarks = [Float](repeating: 0, count: Int(maxFrames) * 4)
        var nfLeg: Int32 = 0
        var nfMarks: Int32 = 0
        var bestIdx: Int32 = -1

        XCTAssertEqual(clip.withUnsafeBufferPointer { buf in
            emb0.withUnsafeBufferPointer { emb in
                ore_speaker_build_fddt(spk, buf.baseAddress, Int32(buf.count), emb.baseAddress, &fddtLegacy, maxFrames, &nfLeg)
            }
        }, ORE_OK)
        let flatOne = oneMark.prototypeEmbeddings.flatMap { $0 }
        let handOne = oneMark.prototypeHandicaps
        XCTAssertEqual(clip.withUnsafeBufferPointer { buf in
            flatOne.withUnsafeBufferPointer { pb in
                handOne.withUnsafeBufferPointer { hb in
                    ore_speaker_build_fddt_marks(
                        spk, buf.baseAddress, Int32(buf.count),
                        pb.baseAddress, hb.baseAddress, 1,
                        &fddtMarks, maxFrames, &nfMarks, &bestIdx, nil, nil
                    )
                }
            }
        }, ORE_OK)
        XCTAssertEqual(nfMarks, nfLeg)
        XCTAssertEqual(bestIdx, 0)
        let countFloats = Int(nfLeg) * 4
        let legSlice = Array(fddtLegacy.prefix(countFloats))
        let marksSlice = Array(fddtMarks.prefix(countFloats))
        XCTAssertEqual(legSlice.map(\.bitPattern), marksSlice.map(\.bitPattern))
        XCTAssertTrue(legSlice.contains { $0 != 0 }, "the engine heard a voice")

        let condLeg = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: emb0, fddt: legSlice))
        let condMarks = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: oneMark.prototypeEmbeddings[Int(bestIdx)], fddt: marksSlice))
        XCTAssertEqual(condLeg, condMarks)

        func runWith(_ cond: SpeakerConditioning) -> (text: String, spanScore: Float, tokens: [(Int32, Int64, Int64, UInt32)]) {
            let status = cond.ownerEmbedding.withUnsafeBufferPointer { eb in
                cond.fddt.withUnsafeBufferPointer { fb in
                    ore_session_set_speaker_cond(session, eb.baseAddress, fb.baseAddress, Int32(cond.steps))
                }
            }
            XCTAssertEqual(status, Int32(ORE_OK.rawValue))
            let runStatus = clip.withUnsafeBufferPointer { buf in
                ore_run(session, buf.baseAddress, Int32(buf.count))
            }
            XCTAssertEqual(runStatus, ORE_OK)
            var spanScore: Float = 0
            XCTAssertEqual("hello".withCString { ore_score_span(session, $0, 0, 2000, &spanScore) }, ORE_OK)
            XCTAssertTrue(spanScore.isFinite && spanScore <= 0)
            let text = ore_text(session).map { String(cString: $0) } ?? ""
            let nTok = ore_token_count(session)
            var toks: [(Int32, Int64, Int64, UInt32)] = []
            for i in 0..<nTok {
                var tk = ore_token()
                if ore_token_at(session, i, &tk) != 0 {
                    toks.append((tk.id, tk.t0_ms, tk.t1_ms, tk.confidence.bitPattern))
                }
            }
            return (text, spanScore, toks)
        }

        let resLeg = runWith(condLeg)
        let resMarks = runWith(condMarks)
        XCTAssertEqual(resLeg.text, resMarks.text)
        XCTAssertEqual(resLeg.spanScore.bitPattern, resMarks.spanScore.bitPattern)
        XCTAssertEqual(resLeg.tokens.count, resMarks.tokens.count)
        for (a, b) in zip(resLeg.tokens, resMarks.tokens) {
            XCTAssertEqual(a.0, b.0)
            XCTAssertEqual(a.1, b.1)
            XCTAssertEqual(a.2, b.2)
            XCTAssertEqual(a.3, b.3)
        }

        // Two-mark profile (spoken orthogonal anchor + whispered matching clip with 0.15 handicap)
        // picks mark 1 over the loud half and produces a distinct encoder conditioning score.
        let dot01 = zip(emb1, emb0).reduce(Float(0)) { $0 + $1.0 * $1.1 }
        var orth = zip(emb1, emb0).map { $0 - dot01 * $1 }
        let orthNorm = sqrt(orth.reduce(Float(0)) { $0 + $1 * $1 })
        orth = orth.map { $0 / max(orthNorm, 1e-6) }
        let twoMarks = VoiceLockProfile(embedding: orth, enrolledSeconds: 12.0, sampleCount: 4, enrolledDeviceUID: "MicA")
            .withMark(VoiceLockPrototype(slot: .whispered, embedding: emb0, voicedSeconds: 10.5, rmsDBFS: -42, immutable: false))
        XCTAssertEqual(twoMarks.prototypeHandicaps, [0.0, 0.15])
        var fddtTwo = [Float](repeating: 0, count: Int(maxFrames) * 4)
        var nfTwo: Int32 = 0
        var bestTwo: Int32 = -1
        let flatTwo = twoMarks.prototypeEmbeddings.flatMap { $0 }
        let handTwo = twoMarks.prototypeHandicaps
        XCTAssertEqual(clip.withUnsafeBufferPointer { buf in
            flatTwo.withUnsafeBufferPointer { pb in
                handTwo.withUnsafeBufferPointer { hb in
                    ore_speaker_build_fddt_marks(
                        spk, buf.baseAddress, Int32(buf.count),
                        pb.baseAddress, hb.baseAddress, 2,
                        &fddtTwo, maxFrames, &nfTwo, &bestTwo, nil, nil
                    )
                }
            }
        }, ORE_OK)
        XCTAssertEqual(nfTwo, nfLeg)
        XCTAssertEqual(bestTwo, 1)
        let condTwo = try XCTUnwrap(
            SpeakerConditioning(
                ownerEmbedding: twoMarks.prototypeEmbeddings[Int(bestTwo)],
                fddt: Array(fddtTwo.prefix(Int(nfTwo) * 4))
            )
        )
        let resTwo = runWith(condTwo)
        XCTAssertNotEqual(resTwo.spanScore.bitPattern, resLeg.spanScore.bitPattern)
        XCTAssertEqual(ore_session_set_speaker_cond(session, nil, nil, 0), Int32(ORE_OK.rawValue))
    }

    private static func voiceGGUFPath() -> String? {
        if let env = ProcessInfo.processInfo.environment["ORE_TEST_VOICE_GGUF"], !env.isEmpty,
           FileManager.default.fileExists(atPath: env) {
            return env
        }
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let sibling = root.deletingLastPathComponent().appending(path: "real/voice.gguf").path
        return FileManager.default.fileExists(atPath: sibling) ? sibling : nil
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
        let modelDir = Self.speakerModelDirectory() ?? URL.temporaryDirectory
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

    func testCleanerComparesTheWholeTakeEvenWhenItsLevelChanges() async throws {
        guard let modelDir = Self.speakerModelDirectory(),
              OreSpeakerEngine.weightFileURL(in: modelDir) != nil else {
            throw XCTSkip("Optional native speaker weights are not installed")
        }
        let diarizer = CoreMLSpeakerDiarizer()
        let quiet = Self.syntheticVoice(fundamentalHz: 120, durationSeconds: 2, amplitude: 0.01)
        let loud = Self.syntheticVoice(fundamentalHz: 230, durationSeconds: 1, amplitude: 0.25)
        let samples = quiet + loud
        let embedding = await diarizer.voiceEmbedding(samples: samples, modelDirectory: modelDir)
        let owner = try XCTUnwrap(embedding)

        // The identical take must match its own embedding. A scan that
        // weights the louder part more heavily gives a different vector.
        for prototypes in [[owner], [owner.map { -$0 }, owner]] {
            let likeness = await diarizer.cleanerLikeness(
                samples: samples, againstPrototypes: prototypes, modelDirectory: modelDir
            )
            XCTAssertEqual(try XCTUnwrap(likeness), 1, accuracy: 1e-5)
        }
    }

    func testInstalledWeSpeakerEmbeddingIsUnitNormAndAmplitudeInvariant() async throws {
        guard let modelDir = Self.speakerModelDirectory() else {
            throw XCTSkip("no wespeaker_v2.mlmodelc under WAI_MODELS_ROOT")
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

    /// Only in the folder of models that the run names, as in the end-to-end
    /// tests. What the installed Ramble uses is never opened.
    static func speakerModelDirectory() -> URL? {
        guard let root = ProcessInfo.processInfo.environment["WAI_MODELS_ROOT"], !root.isEmpty else { return nil }
        let base = URL(fileURLWithPath: root, isDirectory: true)
            .appending(path: "speaker-diarization-coreml", directoryHint: .isDirectory)
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent == "wespeaker_v2.mlmodelc" {
            return url.deletingLastPathComponent()
        }
        return nil
    }

    static func syntheticVoice(
        fundamentalHz: Double, durationSeconds: Double, amplitude: Float, syllables: Bool = false
    ) -> [Float] {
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
            // Four a second, down to a fifth between them.
            let level = syllables ? 0.6 - 0.4 * cos(twoPi * 4.0 * t) : 1
            out[i] = amplitude * Float(s * level)
        }
        return out
    }
}

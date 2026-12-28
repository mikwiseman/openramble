import DictationCore
import Foundation
import XCTest
@testable import LocalASR

final class OreLipLearnerTests: XCTestCase {
    private struct RNG {
        var s: UInt64
        mutating func nextDouble() -> Double {
            s &+= 0x9e3779b97f4a7c15
            var z = s
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
        mutating func normal() -> Double {
            let u1 = max(1e-12, nextDouble())
            let u2 = nextDouble()
            return sqrt(-2.0 * log(u1)) * cos(2.0 * Double.pi * u2)
        }
    }

    private func makeTempDir() throws -> URL {
        let base: URL
        if let custom = ProcessInfo.processInfo.environment["OPENRAMBLE_TEST_SCRATCH"], !custom.isEmpty {
            base = URL(fileURLWithPath: custom, isDirectory: true)
        } else if let tmp = ProcessInfo.processInfo.environment["TMPDIR"], !tmp.isEmpty {
            base = URL(fileURLWithPath: tmp, isDirectory: true)
        } else {
            base = FileManager.default.temporaryDirectory
        }
        let dir = base.appending(
            path: "ore-lip-learner-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// Writes a minimal valid `EYES0001` file with output width `dOut` and
    /// `"half"` input width `2 * dOut` so end-to-end personal `.eyes` copying
    /// and `OreAdapter.openEyesEngine` can be tested offline without models.
    private func writeSyntheticEyesFile(at url: URL, dOut: Int, rng: inout RNG) throws {
        let C = [16, 16, 32]
        let N = [1, 1, 1]
        let K = [3, 3, 3]
        let TB = 1

        struct TensorMeta {
            let name: String
            let shape: [Int]
            let offset: Int
            let numel: Int
        }
        var tensors: [TensorMeta] = []
        var curOff = 0
        func add(_ name: String, _ shape: [Int]) {
            let numel = shape.reduce(1, *)
            tensors.append(TensorMeta(name: name, shape: shape, offset: curOff, numel: numel))
            curOff += (numel * 4 + 63) & ~63
        }

        add("stem.w", [C[0], 80]); add("stem.b", [C[0]])
        add("down1.w", [C[1], 4 * C[0]]); add("down1.b", [C[1]])
        add("down2.w", [C[2], 9 * C[1]]); add("down2.b", [C[2]])
        for g in 0..<3 {
            for bi in 0..<N[g] {
                add("s\(g).\(bi).dw.w", [K[g], K[g], C[g]]); add("s\(g).\(bi).dw.b", [C[g]])
                add("s\(g).\(bi).up.w", [3 * C[g], C[g]]); add("s\(g).\(bi).up.b", [3 * C[g]])
                add("s\(g).\(bi).dn.w", [C[g], 3 * C[g]]); add("s\(g).\(bi).dn.b", [C[g]])
            }
        }
        add("look.w", [5, 5, C[2]]); add("look.b", [C[2]])
        add("proj.w", [dOut, C[2]]); add("proj.b", [dOut])
        add("half.w", [dOut, 2 * dOut]); add("half.b", [dOut])
        for bi in 0..<TB {
            add("t.\(bi).dw.w", [9, dOut]); add("t.\(bi).dw.b", [dOut])
            add("t.\(bi).up.w", [3 * dOut, dOut]); add("t.\(bi).up.b", [3 * dOut])
            add("t.\(bi).dn.w", [dOut, 3 * dOut]); add("t.\(bi).dn.b", [dOut])
        }

        let tJSON = tensors.map { t in
            let s = t.shape.map(String.init).joined(separator: ",")
            return "{\"n\":\"\(t.name)\",\"s\":[\(s)],\"o\":\(t.offset)}"
        }.joined(separator: ",")
        let json = "{\"C\":[16,16,32],\"N\":[1,1,1],\"K\":[3,3,3],\"D\":\(dOut),\"TB\":\(TB),\"t\":[\(tJSON)]}"
        let jsonBytes = Data(json.utf8)
        let blobBase = ((12 + jsonBytes.count + 63) / 64) * 64
        var data = Data(count: blobBase + curOff)
        data.replaceSubrange(0..<8, with: Data("EYES0001".utf8))
        var jlen = UInt32(jsonBytes.count).littleEndian
        withUnsafeBytes(of: &jlen) { data.replaceSubrange(8..<12, with: $0) }
        data.replaceSubrange(12..<(12 + jsonBytes.count), with: jsonBytes)

        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            for t in tensors {
                let dst = base.advanced(by: blobBase + t.offset).assumingMemoryBound(to: Float.self)
                for i in 0..<t.numel {
                    dst[i] = Float(rng.normal()) * 0.05
                }
            }
        }
        try data.write(to: url)
    }

    private func genTake(
        rng: inout RNG,
        D: Int,
        K: Int,
        mean: [Float],
        W: [Float],
        b: [Float],
        noise: Float,
        steps: Int
    ) -> (h: [Float], z: [Float]) {
        var h = [Float](repeating: 0, count: steps * D)
        var z = [Float](repeating: 0, count: steps * K)
        for t in 0..<steps {
            for d in 0..<D { h[t * D + d] = mean[d] + Float(rng.normal()) }
            for k in 0..<K {
                var acc = Double(b[k])
                for d in 0..<D { acc += Double(W[k * D + d]) * Double(h[t * D + d]) }
                acc += Double(noise) * rng.normal()
                z[t * K + k] = Float(acc)
            }
        }
        return (h, z)
    }

    func testMadeUpPersonTwoTapsPersonalEyesCopyRollbackMaxAgeAndForget() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let K = 16
        let D = 2 * K  // 32 -> D_aug = 33 (exact 2:1 ratio of mouth.eyes "half" layer)
        var rng = RNG(s: 0xfeed0001)

        // Write untouched shipped mouth.eyes
        let shippedURL = dir.appending(path: "mouth.eyes", directoryHint: .notDirectory)
        try writeSyntheticEyesFile(at: shippedURL, dOut: K, rng: &rng)
        let shippedBefore = try Data(contentsOf: shippedURL)
        let shippedPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(shippedURL.path))

        let inv = Float(1.0 / sqrt(Double(D)))
        let mean = (0..<D).map { _ in Float(rng.normal()) * 0.5 }
        let wCam1 = (0..<(K * D)).map { _ in Float(rng.normal()) * 0.55 * inv }
        let bCam1 = (0..<K).map { _ in Float(rng.normal()) * 0.3 }
        let wCam2 = (0..<(K * D)).map { _ in Float(rng.normal()) * 0.55 * inv }
        let bCam2 = (0..<K).map { _ in Float(rng.normal()) * 0.3 }
        let wWhisper = (0..<(K * D)).map { _ in Float(rng.normal()) * 0.55 * inv }
        let bWhisper = (0..<K).map { _ in Float(rng.normal()) * 0.3 }
        let wBad = wCam1.map { -$0 }
        let bBad = bCam1.map { -$0 }

        // 2-tap form (8 from layer 16 + 8 from final layer = 16), NO embedded prior -> reads directly from shipped mouth.eyes!
        let formData = try XCTUnwrap(OreLipLearner.packForm(
            dimension: D,
            targetDimension: K,
            taps: [
                .init(layer: 16, srcDim: K / 2, outDim: K / 2),
                .init(layer: -1, srcDim: K / 2, outDim: K / 2),
            ],
            useFloat16: false,
            lambda: 2.0,
            minSteps: 200,
            maxAgeDays: 30,
            judgeMargin: 0.05,
            halfLifeSeconds: 24.0,
            stepMs: 80.0,
            holdoutEvery: 5,
            mean: mean
        ))

        let storeDir = dir.appending(path: "LipSums", directoryHint: .isDirectory)
        let learner = try XCTUnwrap(
            OreLipLearner(formData: formData, shippedEyesPath: shippedPath, storageDirectory: storeDir)
        )
        XCTAssertEqual(learner.halfInputDimension, D)
        XCTAssertEqual(learner.targetDimension, K)
        XCTAssertEqual(learner.tapLayers, [16, -1])
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeDir.path), "must not touch disk until a lesson runs")
        XCTAssertNil(learner.personalEyesModelPath(cameraKey: "cam-1", mode: .normal))

        let today: Int32 = LearnLipsPolicy.utcCalendarDay()

        // Helper splitting z ([steps][K]) into two taps ([steps][K/2], [steps][K/2])
        func splitTaps(_ z: [Float], steps: Int) -> [EncoderTapFrames] {
            let half = K / 2
            var t0 = [Float](repeating: 0, count: steps * half)
            var t1 = [Float](repeating: 0, count: steps * half)
            for s in 0..<steps {
                for j in 0..<half {
                    t0[s * half + j] = z[s * K + j]
                    t1[s * half + j] = z[s * K + half + j]
                }
            }
            return [
                EncoderTapFrames(frames: t0, frameCount: steps, dim: half),
                EncoderTapFrames(frames: t1, frameCount: steps, dim: half),
            ]
        }

        // Teach 15 takes of 25 steps (375 steps >= minSteps 200) on cam-1 normal.
        var holdoutCount = 0
        for take in 1...15 {
            let (h, z) = genTake(rng: &rng, D: D, K: K, mean: mean, W: wCam1, b: bCam1, noise: 0.05, steps: 25)
            let input = LearnLipsLessonInput(
                sessionID: DictationSessionID(),
                engineRun: UInt64(take),
                cameraKey: "cam-1",
                mode: .normal,
                halfInputs: h,
                halfInputDimension: D,
                stepCount: 25,
                seenMask: [UInt8](repeating: 1, count: 25),
                encoderTaps: splitTaps(z, steps: 25),
                dateDays: today
            )
            let outcome = learner.runLesson(input) { false }
            if case let .learned(status, wentToHoldout) = outcome {
                if wentToHoldout { holdoutCount += 1 }
                if take < 8 {
                    XCTAssertFalse(status.isPersonalMapInUse, "must stay off before minSteps")
                }
            } else {
                XCTFail("unexpected outcome \(outcome)")
            }
        }
        XCTAssertEqual(holdoutCount, 3, "every 5th take fills held-out sums")

        let cam1Status = learner.status(cameraKey: "cam-1", mode: .normal)
        XCTAssertTrue(cam1Status.isPersonalMapInUse)
        XCTAssertEqual(cam1Status.learnedSeconds, 30.0, accuracy: 0.01)

        // Personal copy of mouth.eyes exists for cam-1 normal, NOT cam-2 normal or cam-1 whisper!
        let personalPath = try XCTUnwrap(learner.personalEyesModelPath(cameraKey: "cam-1", mode: .normal))
        XCTAssertNotEqual(personalPath.path, shippedPath.path)
        XCTAssertNil(learner.personalEyesModelPath(cameraKey: "cam-2", mode: .normal))
        XCTAssertNil(learner.personalEyesModelPath(cameraKey: "cam-1", mode: .whisper))

        // Shipped mouth.eyes MUST be byte-for-byte untouched; personal copy has IDENTICAL size and opens cleanly!
        XCTAssertEqual(try Data(contentsOf: shippedURL), shippedBefore)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: personalPath.path)).count, shippedBefore.count)
        let openedPersonal = try OreAdapter.openEyesEngine(at: personalPath)
        XCTAssertEqual(openedPersonal.dimension, K)
        XCTAssertEqual(openedPersonal.halfInputDimension, D)
        openedPersonal.setCaptureHalfInput(true)
        XCTAssertTrue(openedPersonal.begin())
        let px = [UInt8](repeating: 120, count: 4 * EyesTakeTimeline.pixelsPerPicture)
        let seen = [UInt8](repeating: 1, count: 4)
        XCTAssertTrue(openedPersonal.feed(pixels: px, seen: seen, count: 4))
        let persOut = try XCTUnwrap(openedPersonal.finish(maxSteps: 2))
        let persH = try XCTUnwrap(openedPersonal.readHalfInput(maxSteps: 2))
        XCTAssertEqual(persOut.count, 2 * K)
        XCTAssertEqual(persH.count, 2 * D)

        // Whispered takes are skipped and must never write unused *-whisper.ormsum or *-whisper.eyes files.
        for take in 1...15 {
            let (h, z) = genTake(rng: &rng, D: D, K: K, mean: mean, W: wWhisper, b: bWhisper, noise: 0.05, steps: 25)
            let input = LearnLipsLessonInput(
                sessionID: DictationSessionID(), engineRun: UInt64(100 + take),
                cameraKey: "cam-1", mode: .whisper, halfInputs: h, halfInputDimension: D,
                stepCount: 25, seenMask: nil, encoderTaps: splitTaps(z, steps: 25), dateDays: today
            )
            XCTAssertEqual(learner.runLesson(input) { false }, .skipped(.whisperNotLearned))
        }
        XCTAssertNil(learner.personalEyesModelPath(cameraKey: "cam-1", mode: .whisper))
        XCTAssertFalse(FileManager.default.fileExists(atPath: learner.storeFileURL(cameraKey: "cam-1", mode: .whisper).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: learner.personalEyesFileURL(cameraKey: "cam-1", mode: .whisper).path))

        // Reload fresh OreLipLearner from disk: persists normal sums & reloads judged status; no whisper state.
        let reloaded = try XCTUnwrap(
            OreLipLearner(formData: formData, shippedEyesPath: shippedPath, storageDirectory: storeDir)
        )
        XCTAssertTrue(reloaded.status(cameraKey: "cam-1", mode: .normal).isPersonalMapInUse)
        XCTAssertFalse(reloaded.status(cameraKey: "cam-1", mode: .whisper).isPersonalMapInUse)

        // Byte-level privacy check on ORMSUM01: exact expected size, hashed filename, no raw camera UID!
        let cam1File = reloaded.storeFileURL(cameraKey: "cam-1", mode: .normal)
        XCTAssertFalse(cam1File.lastPathComponent.contains("cam-1"))
        let bytes = try Data(contentsOf: cam1File)
        XCTAssertEqual(bytes.prefix(8), Data("ORMSUM01".utf8))
        let Da = D + 1
        let oneBytes = 8 + (Da * (Da + 1) / 2) * 8 + Da * K * 4
        let expectedBytes = 64 + oneBytes + 16 + oneBytes
        XCTAssertEqual(bytes.count, expectedBytes)
        XCTAssertNil(bytes.range(of: Data("cam-1".utf8)))

        // Harmful lessons on cam-1 normal must cause judge to revert immediately AND delete personal mouth.eyes copy!
        for take in 1...12 {
            let nextTake = reloaded.status(cameraKey: "cam-1", mode: .normal).takeCount + 1
            let isHoldout = (nextTake % 5 == 0)
            let (h, z) = genTake(
                rng: &rng, D: D, K: K, mean: mean,
                W: isHoldout ? wCam1 : wBad,
                b: isHoldout ? bCam1 : bBad,
                noise: 0.05, steps: 25
            )
            let input = LearnLipsLessonInput(
                sessionID: DictationSessionID(), engineRun: UInt64(200 + take),
                cameraKey: "cam-1", mode: .normal, halfInputs: h, halfInputDimension: D,
                stepCount: 25, seenMask: nil, encoderTaps: splitTaps(z, steps: 25), dateDays: today
            )
            _ = reloaded.runLesson(input) { false }
        }
        XCTAssertFalse(reloaded.status(cameraKey: "cam-1", mode: .normal).isPersonalMapInUse)
        XCTAssertNil(reloaded.personalEyesModelPath(cameraKey: "cam-1", mode: .normal), "personal eyes removed on rollback")
        XCTAssertFalse(FileManager.default.fileExists(atPath: personalPath.path))

        // Separate camera cam-2 learns its own personal mouth.eyes copy independently.
        for take in 1...15 {
            let (h, z) = genTake(rng: &rng, D: D, K: K, mean: mean, W: wCam2, b: bCam2, noise: 0.05, steps: 25)
            let input = LearnLipsLessonInput(
                sessionID: DictationSessionID(), engineRun: UInt64(300 + take),
                cameraKey: "cam-2", mode: .normal, halfInputs: h, halfInputDimension: D,
                stepCount: 25, seenMask: nil, encoderTaps: splitTaps(z, steps: 25), dateDays: today
            )
            _ = reloaded.runLesson(input) { false }
        }
        let cam2Personal = try XCTUnwrap(reloaded.personalEyesModelPath(cameraKey: "cam-2", mode: .normal))

        // NaN input fails honestly without harming cam-2's active personal mouth.eyes.
        var badH = [Float](repeating: 0.5, count: 10 * D)
        badH[3] = .nan
        let nanInput = LearnLipsLessonInput(
            sessionID: DictationSessionID(), engineRun: 999,
            cameraKey: "cam-2", mode: .normal, halfInputs: badH, halfInputDimension: D, stepCount: 10,
            seenMask: nil,
            encoderTaps: [
                EncoderTapFrames(frames: [Float](repeating: 0.1, count: 10 * (K / 2)), frameCount: 10, dim: K / 2),
                EncoderTapFrames(frames: [Float](repeating: 0.1, count: 10 * (K / 2)), frameCount: 10, dim: K / 2),
            ],
            dateDays: today
        )
        XCTAssertEqual(reloaded.runLesson(nanInput) { false }, .failed)
        XCTAssertNotNil(reloaded.personalEyesModelPath(cameraKey: "cam-2", mode: .normal))

        // Deletion ("Forget") wipes memory, sums, AND all personal mouth.eyes copies — shipped file remains intact!
        try reloaded.forgetAll()
        XCTAssertFalse(reloaded.status(cameraKey: "cam-2", mode: .normal).isPersonalMapInUse)
        XCTAssertFalse(reloaded.summary(forCameraKey: nil).hasAnyStoredSums)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cam1File.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cam2Personal.path))
        XCTAssertEqual(try Data(contentsOf: shippedURL), shippedBefore)
    }

    func testBrokenFormFileReturnsNilQuietly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let badURL = dir.appending(path: "mouth.ormine", directoryHint: .notDirectory)
        try Data("NOT_A_FORM".utf8).write(to: badURL)
        let badPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(badURL.path))
        XCTAssertNil(OreLipLearner(formPath: badPath, storageDirectory: dir.appending(path: "Sums")))
    }

    func testOreAdapterTwoEncoderTapsZeroCostWhenOffAndFeedLearnerWithoutSecondRun() async throws {
        let modelURL = repoRootURL().appending(path: "engine/tests/saying.gguf")
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw XCTSkip("saying.gguf not found")
        }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let modelDir = dir.appending(path: "model", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: modelURL, to: modelDir.appending(path: "saying.gguf"))

        let adapter = OreAdapter()
        try await adapter.loadModels(from: modelDir)
        let samples = (0..<16_000).map { i -> Float in
            let t = Float(i) / 16_000.0
            return 0.25 * sin(2 * Float.pi * 220 * t) + 0.10 * cos(2 * Float.pi * 550 * t)
        }

        // 1) Taps off by default -> encoderTapFrames returns nil.
        let r0 = try await adapter.transcribe(samples: samples)
        let run0 = try XCTUnwrap(r0.engineRun)
        let tapOff = await adapter.encoderTapFrames(run: run0)
        XCTAssertNil(tapOff)

        // 2) Enable 2 taps (layer 0 + final layer -1) -> captures both from ONE run without re-running!
        adapter.setEncoderTapLayersImmediately([0, -1])
        let r1 = try await adapter.transcribe(samples: samples)
        let run1 = try XCTUnwrap(r1.engineRun)
        let rawTaps = await adapter.encoderTapFrames(run: run1)
        let taps = try XCTUnwrap(rawTaps)
        XCTAssertEqual(taps.count, 2)
        XCTAssertGreaterThan(taps[0].frameCount, 0)
        XCTAssertEqual(taps[0].frameCount, taps[1].frameCount)
        XCTAssertEqual(taps[0].dim, 16)
        XCTAssertEqual(taps[1].dim, 16)

        // Stale run ID must return nil.
        let stale = await adapter.encoderTapFrames(run: run0)
        XCTAssertNil(stale)

        // 3) Feed both taps directly into a 2-tap OreLipLearner!
        let D = 16, K = 8
        let w0 = [Float](repeating: 0.01, count: K * D)
        let b0 = [Float](repeating: 0.0, count: K)
        let wt0 = [Float](repeating: 0.05, count: (K / 2) * taps[0].dim)
        let wt1 = [Float](repeating: 0.05, count: (K / 2) * taps[1].dim)
        let formData = try XCTUnwrap(OreLipLearner.packForm(
            dimension: D,
            targetDimension: K,
            taps: [
                .init(layer: 0, srcDim: taps[0].dim, outDim: K / 2, weights: wt0),
                .init(layer: -1, srcDim: taps[1].dim, outDim: K / 2, weights: wt1),
            ],
            lambda: 2.0,
            minSteps: 0,
            judgeMargin: 0.0,
            halfLifeSeconds: 0.0,
            w0: w0,
            b0: b0
        ))
        let learner = try XCTUnwrap(OreLipLearner(formData: formData, storageDirectory: dir.appending(path: "Sums")))
        let h = (0..<(taps[0].frameCount * D)).map { Float(($0 % 11) - 5) * 0.1 }
        let input = LearnLipsLessonInput(
            sessionID: DictationSessionID(), engineRun: run1,
            cameraKey: "cam-test", mode: .normal,
            halfInputs: h, halfInputDimension: D, stepCount: taps[0].frameCount, seenMask: nil,
            encoderTaps: taps,
            dateDays: 20_812
        )
        let outcome = learner.runLesson(input) { false }
        if case let .learned(status, _) = outcome {
            XCTAssertGreaterThan(status.learnedSeconds, 0)
        } else {
            XCTFail("expected .learned, got \(outcome)")
        }

        // 4) Turning taps back off returns nil.
        adapter.setEncoderTapLayersImmediately([])
        let r2 = try await adapter.transcribe(samples: samples)
        let run2 = try XCTUnwrap(r2.engineRun)
        let tapOff2 = await adapter.encoderTapFrames(run: run2)
        XCTAssertNil(tapOff2)
        await adapter.unload()
    }
}

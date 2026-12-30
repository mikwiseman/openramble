import CoreVideo
import CryptoKit
import Darwin
import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// Proves Requirement 3 on the real `ORE` engine (`saying.gguf` + real `ORHINT01`
/// sidecars + `ore_eyes_*` C ABI):
/// - Model without `.orhint` sidecar: zero hint calls, camera/eyes never open,
///   text & words identical letter-for-letter.
/// - Model with `.orhint` sidecar: `ore_session_set_hints`, incremental
///   `ore_session_append_hints`, zero-copy `ore_session_set_hints_offset`,
///   and ephemeral spliced second-listen slices.
/// - Voice Lock on and off alongside hints.
/// - Retries (`FileTranscriber` >30 s chunks and priority yield retry).
/// - Cancel (clears session hints cleanly and recovers for next take).
/// - Engine reload (switching between hinted, unhinted, and different-dim models).
/// - `OreAdapter.EyesEngine` C ABI (`ore_eyes_*`) dynamic dimension, chunk
///   invariance, unseen zeroing, and error handling.
final class OreAdapterEncoderHintsTests: XCTestCase {
    private static let sampleRate = 16_000

    // MARK: - Helpers to build real valid ORHINT01 binary files & Eyes files

    private func repoRootURL() -> URL {
        // .../repo/Packages/LocalASR/Tests/LocalASRTests/OreAdapterEncoderHintsTests.swift
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LocalASRTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // LocalASR
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo
    }

    private func sayingGGUFURL() throws -> URL {
        let url = repoRootURL().appending(path: "engine/tests/saying.gguf")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("saying.gguf not found at \(url.path)")
        }
        return url
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let base: URL
        if let custom = ProcessInfo.processInfo.environment["OPENRAMBLE_TEST_SCRATCH"], !custom.isEmpty {
            base = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            base = FileManager.default.temporaryDirectory
        }
        let dir = base.appending(path: "ore-hints-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes a valid `ORHINT01` binary file (`ORE_HINT_I8`, CRC32 verified) matching
    /// `saying.gguf` (`d_model = 16`, `n_layers = 1`, layer `0`).
    private func makeORHINT01Data(dModel: Int = 16, hintDim: Int = 256, scale: Float = 0.25) -> Data {
        func align64(_ n: Int) -> Int { (n + 63) & ~63 }
        func appendLE<T: FixedWidthInteger>(_ v: T, to data: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func crc32(_ bytes: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in bytes {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
                }
            }
            return crc ^ 0xFFFF_FFFF
        }

        let nLayers = 1
        let dtype: UInt32 = 3 // ORE_HINT_I8
        let headerAndDir = 32 + nLayers * 16
        let dataStart = align64(headerAndDir)
        let scaleBytes = align64(dModel * 4)
        let wBytes = dModel * hintDim
        let layerStride = align64(scaleBytes + wBytes)

        var payload = Data(count: layerStride)
        // Row scales: 0.01f for each row of d_model
        for r in 0..<dModel {
            var s = Float(0.01).bitPattern.littleEndian
            payload.replaceSubrange((r * 4)..<(r * 4 + 4), with: withUnsafeBytes(of: &s) { Data($0) })
        }
        // Small deterministic int8 weights
        for i in 0..<wBytes {
            payload[scaleBytes + i] = UInt8(bitPattern: Int8((i % 7) - 3))
        }

        let checksum = crc32(payload)
        var out = Data()
        out.append(contentsOf: "ORHINT01".utf8)
        appendLE(UInt32(1), to: &out) // ORE_HINT_FLAG_DATA_CRC32
        appendLE(UInt32(dModel), to: &out)
        appendLE(UInt32(hintDim), to: &out)
        appendLE(UInt32(nLayers), to: &out)
        appendLE(dtype, to: &out)
        appendLE(checksum, to: &out)

        // Layer entry 0: layer_idx = 0, scale, data_offset = 0
        appendLE(UInt32(0), to: &out)
        appendLE(scale.bitPattern, to: &out)
        appendLE(UInt64(0), to: &out)

        if out.count < dataStart {
            out.append(Data(count: dataStart - out.count))
        }
        out.append(payload)
        return out
    }

    private func makeModelDir(withHintDim hintDim: Int?) throws -> URL {
        let dir = try makeTempDir(hintDim.map { "dim\($0)" } ?? "plain")
        let ggufDest = dir.appending(path: "saying.gguf")
        try FileManager.default.copyItem(at: try sayingGGUFURL(), to: ggufDest)
        if let hintDim {
            let orhint = makeORHINT01Data(dModel: 16, hintDim: hintDim)
            try orhint.write(to: dir.appending(path: "saying.orhint"))
        }
        return dir
    }

    private func refEyesURL(_ filename: String) throws -> LipReadingPolicy.LocalModelPath {
        let base: URL
        if let custom = ProcessInfo.processInfo.environment["OPENRAMBLE_REF_DIR"], !custom.isEmpty {
            base = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            base = repoRootURL().deletingLastPathComponent().appending(path: "ref", directoryHint: .isDirectory)
        }
        let url = base.appending(path: filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("\(filename) not found at \(url.path)")
        }
        return try XCTUnwrap(LipReadingPolicy.LocalModelPath(url.path))
    }

    private func smallFileURL(_ filename: String) throws -> LipReadingPolicy.LocalModelPath {
        let base: URL
        if let custom = ProcessInfo.processInfo.environment["OPENRAMBLE_SMALL_DIR"], !custom.isEmpty {
            base = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            base = repoRootURL().deletingLastPathComponent().appending(path: "small", directoryHint: .isDirectory)
        }
        let url = base.appending(path: filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("\(filename) not found at \(url.path)")
        }
        return try XCTUnwrap(LipReadingPolicy.LocalModelPath(url.path))
    }

    private func physFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// Multi-harmonic modulated speech-like signal (avoids `ore_is_pure_tone`
    /// rejection and gives `PiecePlan` real amplitude contrast on long takes).
    private func makeSpeechClip(seconds: Double, pauseAt: Double? = nil) -> [Float] {
        let count = Int(seconds * Double(Self.sampleRate))
        var out = [Float](repeating: 0, count: count)
        var state: UInt64 = 0x517C_C1B7_2722_0A95
        for i in 0..<count {
            let t = Double(i) / Double(Self.sampleRate)
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Float(Double(state >> 11) / Double(1 << 53) * 2.0 - 1.0)
            if let pauseAt, t >= pauseAt, t < pauseAt + 1.2 {
                out[i] = 0.0005 * noise
                continue
            }
            let phase = t.truncatingRemainder(dividingBy: 0.40)
            var s: Float = 0.001 * noise
            if phase < 0.25 {
                let env = Float(sin(Double.pi * phase / 0.25))
                let h = 0.50 * sin(2 * Double.pi * 145 * t)
                    + 0.30 * sin(2 * Double.pi * 290 * t)
                    + 0.20 * sin(2 * Double.pi * 435 * t)
                s += 0.40 * env * Float(h) + 0.05 * env * noise
            }
            out[i] = s
        }
        return out
    }

    // MARK: - 1. Model without a hints file: nothing changes, eyes never open

    func testModelWithoutHintsFileMakesZeroHintCallsAndRefusesEyesOpen() async throws {
        let dir = try makeModelDir(withHintDim: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let eyesPath = try refEyesURL("eyes-S.eyes")

        let adapter = OreAdapter(gpuEnabled: false)
        try await adapter.loadModels(from: dir)
        let hasHints = await adapter.hasEncoderHints
        let hintDim = await adapter.encoderHintDimension
        XCTAssertFalse(hasHints)
        XCTAssertFalse(adapter.hasEncoderHintsImmediately)
        XCTAssertEqual(hintDim, 0)
        XCTAssertEqual(adapter.encoderHintDimensionImmediately, 0)

        let transcriber = LocalTranscriber(engine: adapter)
        try await transcriber.prepare(modelDirectory: dir)
        XCTAssertFalse(transcriber.hasEncoderHints)
        XCTAssertNil(transcriber.openEyesEngine(at: eyesPath), "eyes engine must not open when model lacks .orhint")

        let clip = makeSpeechClip(seconds: 2.0)
        let baseline = try await adapter.transcribe(samples: clip, timestamps: true)
        XCTAssertFalse(baseline.text.isEmpty)

        // Even if hints are attached in TaskLocal, a model without .orhint skips them completely.
        let fakeHints = EncoderHints(
            takeID: DictationSessionID(),
            revision: 1,
            dimension: 256,
            values: [Float](repeating: 0.5, count: 25 * 256),
            stepOffset: 0
        )
        let withHints = try await RecognitionHints.$current.withValue(fakeHints) {
            try await adapter.transcribe(samples: clip, timestamps: true)
        }
        XCTAssertEqual(withHints.text, baseline.text)
        XCTAssertEqual(withHints.words, baseline.words)

        let stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.setCalls, 0)
        XCTAssertEqual(stats.appendCalls, 0)
        XCTAssertEqual(stats.offsetCalls, 0)
        XCTAssertEqual(stats.lastHintSteps, 0)
        await adapter.unload()
    }

    // MARK: - 2. Model with .orhint: set, incremental append, offset-only reuse, ephemeral clear

    func testHintedModelUsesSetAppendAndOffsetWithoutRedundantUploads() async throws {
        let dir = try makeModelDir(withHintDim: 256)
        defer { try? FileManager.default.removeItem(at: dir) }

        let adapter = OreAdapter(gpuEnabled: false)
        try await adapter.loadModels(from: dir)
        XCTAssertTrue(adapter.hasEncoderHintsImmediately)
        XCTAssertEqual(adapter.encoderHintDimensionImmediately, 256)

        let takeID = DictationSessionID()
        let clip = makeSpeechClip(seconds: 2.0)

        // 1. First piece (20 steps): calls ore_session_set_hints + offset 0.
        let h1 = EncoderHints(
            takeID: takeID,
            revision: 1,
            dimension: 256,
            values: [Float](repeating: 0.25, count: 20 * 256),
            stepOffset: 0,
            stepCount: 20
        )
        _ = try await adapter.transcribe(samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: h1)
        var stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.setCalls, 1)
        XCTAssertEqual(stats.appendCalls, 0)
        XCTAssertEqual(stats.offsetCalls, 1)
        XCTAssertEqual(stats.lastStepOffset, 0)
        XCTAssertEqual(stats.lastHintSteps, 20)

        // 2. Second piece of the same take/revision with 15 MORE steps -> ore_session_append_hints + offset 20!
        let h2 = EncoderHints(
            takeID: takeID,
            revision: 1,
            dimension: 256,
            values: [Float](repeating: 0.25, count: 35 * 256),
            stepOffset: 20,
            stepCount: 15
        )
        _ = try await adapter.transcribe(samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: h2)
        stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.setCalls, 1, "must append rather than re-upload whole take")
        XCTAssertEqual(stats.appendCalls, 1)
        XCTAssertEqual(stats.offsetCalls, 2)
        XCTAssertEqual(stats.lastStepOffset, 20)
        XCTAssertEqual(stats.lastHintSteps, 35)

        // 3. Third piece / retry sharing the exact same 35-step buffer -> offset-only, ZERO upload!
        let h3 = EncoderHints(
            takeID: takeID,
            revision: 1,
            dimension: 256,
            values: h2.values,
            stepOffset: 10,
            stepCount: 25
        )
        _ = try await adapter.transcribe(samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: h3)
        stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.setCalls, 1)
        XCTAssertEqual(stats.appendCalls, 1)
        XCTAssertEqual(stats.offsetCalls, 3)
        XCTAssertEqual(stats.lastStepOffset, 10)

        // 4. Ephemeral spliced second listen -> sets ephemeral hints and clears in defer!
        let spliced = EncoderHints(
            takeID: takeID,
            revision: 1,
            dimension: 256,
            values: [Float](repeating: 0.5, count: 16 * 256),
            stepOffset: 0,
            stepCount: 16,
            isEphemeral: true
        )
        _ = try await adapter.transcribe(samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: spliced)
        stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.setCalls, 2)
        XCTAssertEqual(stats.lastHintSteps, 0, "ephemeral second-listen hints must clear on exit")

        // 5. Subsequent no-hints run -> zero hints left on session.
        _ = try await adapter.transcribe(samples: clip)
        stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.lastHintSteps, 0)
        await adapter.unload()
    }

    // MARK: - 3. Voice Lock on and off alongside hints

    func testVoiceLockOnAndOffWithEncoderHints() async throws {
        let dir = try makeModelDir(withHintDim: 256)
        defer { try? FileManager.default.removeItem(at: dir) }

        let adapter = OreAdapter(gpuEnabled: false)
        try await adapter.loadModels(from: dir)

        let clip = makeSpeechClip(seconds: 2.0)
        let hints = EncoderHints(
            takeID: DictationSessionID(),
            revision: 1,
            dimension: 256,
            values: [Float](repeating: 0.3, count: 25 * 256),
            stepOffset: 0
        )
        let ownerEmbedding = [Float](repeating: 0.0625, count: 256)
        let fddt = [Float](repeating: 0.5, count: 25 * 4)
        let cond = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: ownerEmbedding, fddt: fddt))

        // Voice Lock ON + hints
        let locked = try await adapter.transcribe(
            samples: clip,
            timestamps: true,
            speakerConditioning: cond,
            encoderHints: hints
        )
        XCTAssertFalse(locked.text.isEmpty)

        // Voice Lock OFF + hints
        let unlocked = try await adapter.transcribe(
            samples: clip,
            timestamps: true,
            speakerConditioning: nil,
            encoderHints: hints
        )
        XCTAssertEqual(unlocked.text, locked.text)
        XCTAssertFalse(unlocked.usedSpeakerConditioning)

        // Voice Lock OFF + no hints (clears session hints cleanly)
        let plain = try await adapter.transcribe(samples: clip, timestamps: true)
        XCTAssertEqual(plain.text, locked.text)
        let stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.lastHintSteps, 0)
        await adapter.unload()
    }

    // MARK: - 4. Cancel clears session hints and recovers cleanly

    func testCancelledRunClearsHintsAndNextTakeRunsCleanly() async throws {
        let dir = try makeModelDir(withHintDim: 256)
        defer { try? FileManager.default.removeItem(at: dir) }

        let adapter = OreAdapter(gpuEnabled: false)
        try await adapter.loadModels(from: dir)

        let clip = makeSpeechClip(seconds: 2.0)
        let hints = EncoderHints(
            takeID: DictationSessionID(),
            revision: 1,
            dimension: 256,
            values: [Float](repeating: 0.4, count: 25 * 256),
            stepOffset: 0
        )

        // Yield-cancelled run must clear session hints and not poison the adapter.
        let cancelled = try await adapter.transcribe(
            batch: [clip],
            timestamps: false,
            speakerConditioning: nil,
            encoderHints: hints,
            shouldYield: { true }
        )
        guard case .failure(.cancelled) = cancelled.first else {
            return XCTFail("expected .cancelled")
        }
        var stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.lastHintSteps, 0, "cancelled run must not leave hints resident on session")

        // Next take runs cleanly with fresh hints.
        let next = try await adapter.transcribe(
            samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: hints
        )
        XCTAssertFalse(next.text.isEmpty)
        stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.lastHintSteps, 25)
        await adapter.unload()
    }

    // MARK: - 5. Engine reload across hinted, unhinted, and different hint dimensions

    func testEngineReloadUpdatesHintAvailabilityAndRejectsMismatchedDimensionsSafely() async throws {
        let dir256 = try makeModelDir(withHintDim: 256)
        let dirPlain = try makeModelDir(withHintDim: nil)
        let dir384 = try makeModelDir(withHintDim: 384)
        defer {
            try? FileManager.default.removeItem(at: dir256)
            try? FileManager.default.removeItem(at: dirPlain)
            try? FileManager.default.removeItem(at: dir384)
        }

        let adapter = OreAdapter(gpuEnabled: false)
        let clip = makeSpeechClip(seconds: 1.5)

        // 1. Load dim-256 hinted model
        try await adapter.loadModels(from: dir256)
        XCTAssertTrue(adapter.hasEncoderHintsImmediately)
        XCTAssertEqual(adapter.encoderHintDimensionImmediately, 256)
        let h256 = EncoderHints(
            takeID: DictationSessionID(), revision: 1, dimension: 256,
            values: [Float](repeating: 0.2, count: 20 * 256), stepOffset: 0
        )
        _ = try await adapter.transcribe(samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: h256)

        // 2. Unload -> hint flags reset to false / 0
        await adapter.unload()
        XCTAssertFalse(adapter.hasEncoderHintsImmediately)
        XCTAssertEqual(adapter.encoderHintDimensionImmediately, 0)

        // 3. Reload unhinted model -> camera/hints disabled
        try await adapter.loadModels(from: dirPlain)
        XCTAssertFalse(adapter.hasEncoderHintsImmediately)
        XCTAssertEqual(adapter.encoderHintDimensionImmediately, 0)
        _ = try await adapter.transcribe(samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: h256)
        let plainStats = await adapter.encoderHintStats()
        XCTAssertEqual(plainStats.setCalls, 0)

        // 4. Reload dim-384 hinted model -> dim-256 hints fail closed safely (zero crash, zero setCalls)
        try await adapter.loadModels(from: dir384)
        XCTAssertTrue(adapter.hasEncoderHintsImmediately)
        XCTAssertEqual(adapter.encoderHintDimensionImmediately, 384)
        let res = try await adapter.transcribe(samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: h256)
        XCTAssertFalse(res.text.isEmpty)
        let stats384 = await adapter.encoderHintStats()
        XCTAssertEqual(stats384.setCalls, 0, "mismatched hint dimension must fail closed without calling set_hints")

        // Valid dim-384 hints apply cleanly!
        let h384 = EncoderHints(
            takeID: DictationSessionID(), revision: 1, dimension: 384,
            values: [Float](repeating: 0.2, count: 20 * 384), stepOffset: 0
        )
        _ = try await adapter.transcribe(samples: clip, timestamps: false, speakerConditioning: nil, encoderHints: h384)
        let after384 = await adapter.encoderHintStats()
        XCTAssertEqual(after384.setCalls, 1)
        XCTAssertEqual(after384.lastHintSteps, 20)
        await adapter.unload()
    }

    // MARK: - 6. Long take (>30 s) chunking in LocalTranscriber / FileTranscriber preserves step offsets

    func testLongTakeOver30sSlicesHintOffsetsPerChunkInFileTranscriber() async throws {
        let dir = try makeModelDir(withHintDim: 256)
        defer { try? FileManager.default.removeItem(at: dir) }

        let adapter = OreAdapter(gpuEnabled: false)
        let transcriber = LocalTranscriber(engine: adapter)
        try await transcriber.prepare(modelDirectory: dir)

        // 36 s take with a 1.2 s pause at 18 s (forces FileTranscriber >30 s chunking into 2 chunks).
        let longClip = makeSpeechClip(seconds: 36.0, pauseAt: 18.0)
        let totalSteps = (longClip.count + 1_279) / 1_280  // 450 steps
        let takeHints = EncoderHints(
            takeID: DictationSessionID(),
            revision: 1,
            dimension: 256,
            values: [Float](repeating: 0.15, count: totalSteps * 256),
            stepOffset: 0,
            stepCount: totalSteps
        )

        let result = try await RecognitionHints.$current.withValue(takeHints) {
            try await transcriber.transcribe(samples: longClip)
        }
        XCTAssertFalse(result.text.isEmpty)
        let stats = await adapter.encoderHintStats()
        // Uploaded ONCE, then offset shifted for every subsequent chunk!
        XCTAssertEqual(stats.setCalls, 1, "long-take chunks should reuse one cached take hint upload")
        XCTAssertGreaterThanOrEqual(stats.offsetCalls, 2, "each chunk must set its own 80 ms step offset")
        XCTAssertGreaterThan(stats.lastStepOffset, 0, "later chunk must advance stepOffset past 0")
        await transcriber.unload()
    }

    // MARK: - 7. OreAdapter.EyesEngine (real `ore_eyes_*` C ABI) dynamic dim, chunk invariance, error safety

    func testOreEyesEngineReadsDynamicDimensionsAndStreamsChunkInvariantly() throws {
        let dir = try makeTempDir("eyes-abi")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Test both real Size S (256) and Size M (384) dynamically read from .eyes headers.
        let pathS = try refEyesURL("eyes-S.eyes")
        let pathM = try refEyesURL("eyes-M.eyes")
        let eyesS = try OreAdapter.openEyesEngine(at: pathS)
        let eyesM = try OreAdapter.openEyesEngine(at: pathM)
        XCTAssertEqual(eyesS.dimension, 256)
        XCTAssertEqual(eyesM.dimension, 384)

        // Invalid file fails with descriptive reason.
        let badURL = dir.appending(path: "bad.eyes")
        try Data("NOTEYES!".utf8).write(to: badURL)
        let badPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(badURL.path))
        XCTAssertThrowsError(try OreAdapter.openEyesEngine(at: badPath)) { error in
            guard case let ASREngineError.modelsUnavailable(msg) = error else {
                return XCTFail("expected modelsUnavailable, got \(error)")
            }
            XCTAssertFalse(msg.isEmpty)
        }

        // 7 pictures (odd count -> 4 steps of 80 ms):
        // Step 0 (0,1): seen, seen -> non-zero
        // Step 1 (2,3): unseen, unseen -> exact 0.0
        // Step 2 (4,5): unseen, seen -> non-zero
        // Step 3 (6, tail): seen -> non-zero
        let nPics = 7
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        var pixels = [UInt8](repeating: 0, count: nPics * pxPerPic)
        let seen: [UInt8] = [1, 1, 0, 0, 0, 1, 1]
        for i in 0..<nPics where seen[i] != 0 {
            for p in 0..<pxPerPic {
                pixels[i * pxPerPic + p] = UInt8((i * 37 + p) & 0xFF)
            }
        }

        // Whole-take feed
        XCTAssertTrue(eyesS.begin())
        XCTAssertTrue(eyesS.feed(pixels: pixels, seen: seen, count: nPics))
        let whole = try XCTUnwrap(eyesS.finish(maxSteps: 16))
        XCTAssertEqual(whole.count, 4 * 256)
        // Step 1 (neither 2 nor 3 seen) MUST be exact all zeros!
        XCTAssertTrue(whole[(1 * 256)..<(2 * 256)].allSatisfy { $0 == 0 })
        // Seen steps 0, 2, 3 must be non-zero!
        XCTAssertTrue(whole[0..<256].contains { $0 != 0 })
        XCTAssertTrue(whole[(2 * 256)..<(3 * 256)].contains { $0 != 0 })
        XCTAssertTrue(whole[(3 * 256)..<(4 * 256)].contains { $0 != 0 })

        // Chunked feed (1 picture at a time, and 3 at a time) must agree with whole-take!
        for chunkSize in [1, 3] {
            XCTAssertTrue(eyesS.begin())
            var offset = 0
            while offset < nPics {
                let take = min(chunkSize, nPics - offset)
                let pSlice = Array(pixels[(offset * pxPerPic)..<((offset + take) * pxPerPic)])
                let sSlice = Array(seen[offset..<(offset + take)])
                XCTAssertTrue(eyesS.feed(pixels: pSlice, seen: sSlice, count: take))
                offset += take
            }
            let chunked = try XCTUnwrap(eyesS.finish(maxSteps: 16))
            XCTAssertEqual(chunked.count, whole.count)
            var maxDiff: Float = 0
            for i in 0..<whole.count {
                maxDiff = max(maxDiff, abs(chunked[i] - whole[i]))
            }
            XCTAssertLessThan(maxDiff, 1e-4, "chunk size \(chunkSize) must match whole-take within tolerance")
        }
    }

    // MARK: - 8. End-to-end DictationController + LiveEyesTakeHints + OreAdapter + real ORE + same-as-today

    @MainActor
    func testEndToEndDictationControllerStreamsRealOreEyesIntoRealOreAdapter() async throws {
        let dirHinted = try makeModelDir(withHintDim: 256)
        let dirPlain = try makeModelDir(withHintDim: nil)
        defer {
            try? FileManager.default.removeItem(at: dirHinted)
            try? FileManager.default.removeItem(at: dirPlain)
        }
        let eyesPath = try refEyesURL("eyes-S.eyes")
        let clip = makeSpeechClip(seconds: 2.0)

        final class StubCapture: AudioCapturing, @unchecked Sendable {
            let samples: [Float]
            let url = URL(fileURLWithPath: "/tmp/e2e-eyes-test.wav")
            init(samples: [Float]) { self.samples = samples }
            func startRecording() async throws -> URL { url }
            func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2.0) }
            func freezeRecording() async throws -> CapturedRecording {
                CapturedRecording(url: url, duration: 2.0, samples: samples)
            }
            func abortRecording() async {}
        }

        final class StubCamera: LipCameraCapturing, @unchecked Sendable {
            private final class Take: LipCameraTake, @unchecked Sendable {
                let sessionID: DictationSessionID
                let cuts: AsyncStream<LipCutFrame>
                private let cont: AsyncStream<LipCutFrame>.Continuation
                let allCuts: [LipCutFrame]
                let start: Double
                init(sessionID: DictationSessionID, start: Double) {
                    self.sessionID = sessionID
                    self.start = start
                    let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                    cuts = s
                    cont = c
                    var list: [LipCutFrame] = []
                    for i in 0..<50 {
                        let cut = LipCutFrame(
                            timestampSeconds: start + Double(i) * 0.040,
                            mouth88: [UInt8](repeating: UInt8((i * 5 + 17) & 0xFF), count: LipCutFrame.eyesPixelsPerCrop),
                            faceSeen: true
                        )
                        list.append(cut)
                        c.yield(cut)
                    }
                    allCuts = list
                }
                func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                    cont.finish()
                    return LipCutTakeSnapshot(cameraUID: "stub", audioStartTimestamp: start, audioEndTimestamp: audioEndTimestamp, cuts: allCuts)
                }
                func cancel() async { cont.finish() }
            }
            private let lock = NSLock()
            private var _starts = 0
            var starts: Int { lock.withLock { _starts } }
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                lock.withLock { _starts += 1 }
                return Take(sessionID: session, start: audioStartTimestamp)
            }
            func cancelAll() {}
        }

        final class StubInserter: TextInserting, @unchecked Sendable {
            private let lock = NSLock()
            private var _texts: [String] = []
            var texts: [String] { lock.withLock { _texts } }
            func insert(_ text: String, into target: TargetApplication?) async throws { lock.withLock { _texts.append(text) } }
            func pressReturn() async throws {}
            func frontmostApplication() -> TargetApplication? { nil }
        }

        struct NoOverlay: OverlayPresenting {
            func present(_ state: DictationState, elapsed: TimeInterval) async {}
            func dismiss() async {}
            func presentNotice(_ notice: DictationNotice) async {}
        }
        struct NoSound: Sounding { func playAttention() async {} }

        /// The app's cleaner, without cleaning: the take is one for the lips.
        final class LipsTake: VoiceCleanerTakeRunning, @unchecked Sendable {
            let read: @Sendable ([Float]) async throws -> ASRResult
            init(read: @escaping @Sendable ([Float]) async throws -> ASRResult) { self.read = read }
            func hear(_ samples: [Float]) {}
            func cancel() {}
            func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
                guard RecognitionHints.current != nil, let result = try? await read(plainSamples) else { return nil }
                return CleanedTakeReading(result: result, cleanedSamples: plainSamples, lips: .init(door: 0.2))
            }
        }

        func runFull(modelDir: URL) async throws -> (text: String, cameraStarts: Int, hintStats: OreAdapter.HintCallStats) {
            let adapter = OreAdapter(gpuEnabled: false)
            let transcriber = LocalTranscriber(engine: adapter)
            try await transcriber.prepare(modelDirectory: modelDir)
            let camera = StubCamera()
            let inserter = StubInserter()
            // An English take read with the Lock.
            let read: @Sendable ([Float]) async throws -> ASRResult = { samples in
                let r = try await transcriber.transcribeTimed(samples: samples)
                // The made-up sound is heard partly in Russian, and a take with
                // other than Latin letters is not one for the camera.
                let heard = (r.text.applyingTransform(.toLatin, reverse: false) ?? "").filter(\.isASCII)
                return ASRResult(
                    text: heard.isEmpty ? "" : "this is in the book with \(heard)",
                    words: r.words,
                    audioDuration: r.audioDuration,
                    processingDuration: r.processingDuration,
                    usedSpeakerConditioning: true
                )
            }
            let controller = DictationController(
                capture: StubCapture(samples: clip),
                transcribe: { try await transcriber.transcribe(fileURL: $0) },
                transcribeSamples: read,
                inserter: inserter,
                overlay: NoOverlay(),
                sounds: NoSound()
            )
            controller.voiceCleaner = { VoiceCleanerSource { LipsTake(read: read) } }
            controller.encoderHints = {
                let config = EyesHintsPolicy.Configuration(
                    isSwitchOn: true,
                    isPlatformSupported: true,
                    isCameraBusyWithScreenRecording: false,
                    modelHasEncoderHints: transcriber.hasEncoderHints,
                    modelHintDimension: transcriber.encoderHintDimension,
                    eyesModelPath: eyesPath.path,
                    isEyesModelFilePresent: true,
                    keyUpWaitLimit: .milliseconds(200)
                )
                guard EyesHintsPolicy.shouldOpenCamera(config) == .capture else { return nil }
                return EyesTakeSource(
                    config: config,
                    camera: camera,
                    makeLiveEngine: { transcriber.openEyesEngine(at: eyesPath) }
                )
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            let wait1 = ContinuousClock.now.advanced(by: .seconds(60))
            while controller.state != .listening, ContinuousClock.now < wait1 {
                try? await Task.sleep(for: .milliseconds(5))
            }
            try? await Task.sleep(for: .milliseconds(25))
            controller.stop()
            let wait2 = ContinuousClock.now.advanced(by: .seconds(60))
            while controller.state != .idle, ContinuousClock.now < wait2 {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let stats = await adapter.encoderHintStats()
            await transcriber.unload()
            return (inserter.texts.first ?? "", camera.starts, stats)
        }

        // 1. Model WITH saying.orhint: camera opens, real ore_eyes streams, real ore_session_set_hints runs!
        let hinted = try await runFull(modelDir: dirHinted)
        XCTAssertFalse(hinted.text.isEmpty)
        XCTAssertEqual(hinted.cameraStarts, 1)
        XCTAssertEqual(hinted.hintStats.setCalls, 1)
        XCTAssertGreaterThan(hinted.hintStats.lastHintSteps, 0)

        // 2. Model WITHOUT saying.orhint: camera NEVER opens, zero hint calls, identical text!
        let plain = try await runFull(modelDir: dirPlain)
        XCTAssertEqual(plain.cameraStarts, 0, "camera must not open for model without hints file")
        XCTAssertEqual(plain.hintStats.setCalls, 0)
        XCTAssertEqual(plain.hintStats.lastHintSteps, 0)
        XCTAssertEqual(plain.text, hinted.text)
    }

    // MARK: - 9. Same-as-today proof on real ORE (switch off, no camera, no usable picture, no taught file)

    @MainActor
    func testSameAsTodayLetterForLetterOnRealOreEngine() async throws {
        let dirHinted = try makeModelDir(withHintDim: 256)
        let dirPlain = try makeModelDir(withHintDim: nil)
        defer {
            try? FileManager.default.removeItem(at: dirHinted)
            try? FileManager.default.removeItem(at: dirPlain)
        }
        let eyesPath = try refEyesURL("eyes-S.eyes")
        let clip = makeSpeechClip(seconds: 2.0)

        final class FixedCapture: AudioCapturing, @unchecked Sendable {
            let samples: [Float]
            let url = URL(fileURLWithPath: "/tmp/same-as-today.wav")
            init(samples: [Float]) { self.samples = samples }
            func startRecording() async throws -> URL { url }
            func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2.0) }
            func freezeRecording() async throws -> CapturedRecording {
                CapturedRecording(url: url, duration: 2.0, samples: samples)
            }
            func abortRecording() async {}
        }

        final class ModeCamera: LipCameraCapturing, @unchecked Sendable {
            enum Mode: Sendable { case none, allUnseen }
            private final class Take: LipCameraTake, @unchecked Sendable {
                let sessionID: DictationSessionID
                let cuts: AsyncStream<LipCutFrame>
                private let cont: AsyncStream<LipCutFrame>.Continuation
                init(sessionID: DictationSessionID, start: Double) {
                    self.sessionID = sessionID
                    let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                    cuts = s
                    cont = c
                    for i in 0..<50 { c.yield(.unseen(at: start + Double(i) * 0.040)) }
                }
                func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot { cont.finish(); return .empty }
                func cancel() async { cont.finish() }
            }
            let mode: Mode
            private let lock = NSLock()
            private var _starts = 0
            var starts: Int { lock.withLock { _starts } }
            init(_ mode: Mode) { self.mode = mode }
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                lock.withLock { _starts += 1 }
                switch mode {
                case .none: return nil
                case .allUnseen: return Take(sessionID: session, start: audioStartTimestamp)
                }
            }
            func cancelAll() {}
        }

        final class OutBox: TextInserting, @unchecked Sendable {
            private let lock = NSLock()
            private var _text = ""
            private var _words: [ASRResult.Word] = []
            var text: String { lock.withLock { _text } }
            var words: [ASRResult.Word] { lock.withLock { _words } }
            func setWords(_ w: [ASRResult.Word]) { lock.withLock { _words = w } }
            func insert(_ text: String, into _: TargetApplication?) async throws { lock.withLock { _text = text } }
            func pressReturn() async throws {}
            func frontmostApplication() -> TargetApplication? { nil }
        }
        struct QuietOverlay: OverlayPresenting {
            func present(_: DictationState, elapsed _: TimeInterval) async {}
            func dismiss() async {}
            func presentNotice(_: DictationNotice) async {}
        }
        struct QuietSound: Sounding { func playAttention() async {} }

        func runCase(
            modelDir: URL,
            switchOn: Bool,
            eyesFilePresent: Bool,
            camera: ModeCamera?
        ) async throws -> (text: String, words: [ASRResult.Word], cameraStarts: Int, stats: OreAdapter.HintCallStats) {
            let adapter = OreAdapter(gpuEnabled: false)
            let transcriber = LocalTranscriber(engine: adapter)
            try await transcriber.prepare(modelDirectory: modelDir)
            let out = OutBox()
            let controller = DictationController(
                capture: FixedCapture(samples: clip),
                transcribe: { try await transcriber.transcribe(fileURL: $0) },
                transcribeSamples: { samples in
                    let r = try await transcriber.transcribeTimed(samples: samples)
                    out.setWords(r.words)
                    return r
                },
                inserter: out,
                overlay: QuietOverlay(),
                sounds: QuietSound()
            )
            if let camera {
                controller.encoderHints = {
                    let cfg = EyesHintsPolicy.Configuration(
                        isSwitchOn: switchOn,
                        isPlatformSupported: true,
                        isCameraBusyWithScreenRecording: false,
                        modelHasEncoderHints: transcriber.hasEncoderHints,
                        modelHintDimension: transcriber.encoderHintDimension,
                        eyesModelPath: eyesPath.path,
                        isEyesModelFilePresent: eyesFilePresent,
                        keyUpWaitLimit: .milliseconds(50)
                    )
                    guard EyesHintsPolicy.shouldOpenCamera(cfg) == .capture else { return nil }
                    return EyesTakeSource(
                        config: cfg,
                        camera: camera,
                        makeLiveEngine: { transcriber.openEyesEngine(at: eyesPath) }
                    )
                }
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            let d1 = ContinuousClock.now.advanced(by: .seconds(60))
            while controller.state != .listening, ContinuousClock.now < d1 {
                try? await Task.sleep(for: .milliseconds(5))
            }
            try? await Task.sleep(for: .milliseconds(15))
            controller.stop()
            let d2 = ContinuousClock.now.advanced(by: .seconds(60))
            while controller.state != .idle, ContinuousClock.now < d2 {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let stats = await adapter.encoderHintStats()
            await transcriber.unload()
            return (out.text, out.words, camera?.starts ?? 0, stats)
        }

        // Baseline: today's app with Eyes completely unwired.
        let baseline = try await runCase(modelDir: dirHinted, switchOn: false, eyesFilePresent: false, camera: nil)
        XCTAssertFalse(baseline.text.isEmpty)

        // (1) Switch off
        let cOff = ModeCamera(.allUnseen)
        let rOff = try await runCase(modelDir: dirHinted, switchOn: false, eyesFilePresent: true, camera: cOff)
        XCTAssertEqual(rOff.cameraStarts, 0)
        XCTAssertEqual(rOff.stats.setCalls, 0)
        XCTAssertEqual(rOff.text, baseline.text)
        XCTAssertEqual(rOff.words, baseline.words)

        // (2) No camera
        let cNone = ModeCamera(.none)
        let rNone = try await runCase(modelDir: dirHinted, switchOn: true, eyesFilePresent: true, camera: cNone)
        XCTAssertEqual(rNone.stats.setCalls, 0)
        XCTAssertEqual(rNone.text, baseline.text)
        XCTAssertEqual(rNone.words, baseline.words)

        // (3) No usable picture (all unseen)
        let cUnseen = ModeCamera(.allUnseen)
        let rUnseen = try await runCase(modelDir: dirHinted, switchOn: true, eyesFilePresent: true, camera: cUnseen)
        XCTAssertEqual(rUnseen.stats.setCalls, 0)
        XCTAssertEqual(rUnseen.text, baseline.text)
        XCTAssertEqual(rUnseen.words, baseline.words)

        // (4) No taught .eyes file
        let cNoEyes = ModeCamera(.allUnseen)
        let rNoEyes = try await runCase(modelDir: dirHinted, switchOn: true, eyesFilePresent: false, camera: cNoEyes)
        XCTAssertEqual(rNoEyes.cameraStarts, 0)
        XCTAssertEqual(rNoEyes.stats.setCalls, 0)
        XCTAssertEqual(rNoEyes.text, baseline.text)
        XCTAssertEqual(rNoEyes.words, baseline.words)

        // (5) Voice model without .orhint file
        let cNoHint = ModeCamera(.allUnseen)
        let rNoHint = try await runCase(modelDir: dirPlain, switchOn: true, eyesFilePresent: true, camera: cNoHint)
        XCTAssertEqual(rNoHint.cameraStarts, 0)
        XCTAssertEqual(rNoHint.stats.setCalls, 0)
        XCTAssertEqual(rNoHint.text, baseline.text)
        XCTAssertEqual(rNoHint.words, baseline.words)
    }

    // MARK: - 10. Real OreMouthFinder CVPixelBuffer integration

    func testOreMouthFinderZeroAllocProcessesPixelBuffersAndResetsCleanly() throws {
        let finder = OreMouthFinder()
        XCTAssertGreaterThan(finder.trackerStateBytes, 0)

        for fmt in [
            kCVPixelFormatType_32BGRA,
            kCVPixelFormatType_OneComponent8,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ] {
            var pb: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, fmt, nil, &pb)
            XCTAssertEqual(status, kCVReturnSuccess)
            let buffer = try XCTUnwrap(pb)
            var outCut = [UInt8](repeating: 0xAA, count: LipCutFrame.eyesPixelsPerCrop)
            let res = outCut.withUnsafeMutableBufferPointer { ptr in
                finder.processZeroAlloc(pixelBuffer: buffer, outCut: ptr.baseAddress!, orientation: .up)
            }
            // Blank synthetic frame has no face -> unseen, zeroed cut, valid LipCutFrame.
            XCTAssertFalse(res.hasFace)
            XCTAssertTrue(outCut.allSatisfy { $0 == 0 })
            let cut = res.hasFace
                ? LipCutFrame(timestampSeconds: 0.04, mouth88: outCut, faceSeen: true)
                : LipCutFrame.unseen(at: 0.04)
            XCTAssertTrue(cut.isValid)
        }
        finder.reset()
        XCTAssertEqual(finder.totalFramesProcessed, 0)
    }

    // MARK: - 11. Real ORE Eyes rolling-epoch seam parity & 20-minute flat memory

    func testRealOreEyesRollingEpochSeamMatchesUnsplitSinglePass() async throws {
        let eyesPath = try refEyesURL("eyes-S.eyes")
        let nPics = 260 // 10.4 s = 130 steps
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        var rawCuts: [LipCutFrame] = []
        rawCuts.reserveCapacity(nPics)
        var flatPx = [UInt8](repeating: 0, count: nPics * pxPerPic)
        let flatSeen = [UInt8](repeating: 1, count: nPics)
        for i in 0..<nPics {
            var buf = [UInt8](repeating: 0, count: pxPerPic)
            let base = UInt8((i * 13 + 31) & 0xFF)
            for k in 0..<pxPerPic { buf[k] = base &+ UInt8(k & 63) }
            flatPx.replaceSubrange((i * pxPerPic)..<((i + 1) * pxPerPic), with: buf)
            rawCuts.append(LipCutFrame(timestampSeconds: Double(i) * 0.040, mouth88: buf, faceSeen: true))
        }

        // Unsplit reference pass through real Size S engine
        let refEngine = try OreAdapter.openEyesEngine(at: eyesPath)
        XCTAssertTrue(refEngine.begin())
        XCTAssertTrue(refEngine.feed(pixels: flatPx, seen: flatSeen, count: nPics))
        let refFloats = try XCTUnwrap(refEngine.finish(maxSteps: 130))
        XCTAssertEqual(refFloats.count, 130 * 256)

        // Streaming pass through LiveEyesTakeHints with forced rollovers every 100 frames (2 rollovers!)
        final class StreamCam: LipCameraCapturing, @unchecked Sendable {
            private final class Take: LipCameraTake, @unchecked Sendable {
                let sessionID: DictationSessionID
                let cuts: AsyncStream<LipCutFrame>
                let cont: AsyncStream<LipCutFrame>.Continuation
                init(sessionID: DictationSessionID) {
                    self.sessionID = sessionID
                    let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                    cuts = s
                    cont = c
                }
                func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot { cont.finish(); return .empty }
                func cancel() async { cont.finish() }
            }
            private let lock = NSLock()
            private var take: Take?
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                let t = Take(sessionID: session)
                lock.withLock { take = t }
                return t
            }
            func yield(_ cut: LipCutFrame) { lock.withLock { take }?.cont.yield(cut) }
            func cancelAll() {}
        }

        let cam = StreamCam()
        let cfg = EyesHintsPolicy.Configuration(
            isSwitchOn: true, isPlatformSupported: true, isCameraBusyWithScreenRecording: false,
            modelHasEncoderHints: true, modelHintDimension: 256,
            eyesModelPath: eyesPath.path, isEyesModelFilePresent: true,
            keyUpWaitLimit: .seconds(2)
        )
        let src = EyesTakeSource(
            config: cfg,
            camera: cam,
            makeLiveEngine: { try? OreAdapter.openEyesEngine(at: eyesPath) },
            nowSeconds: { 0.0 },
            liveRolloverPictures: 100,
            liveRetainedFinalSteps: 512
        )
        let take = LiveEyesTakeHints(sessionID: DictationSessionID(), source: src)
        try? await Task.sleep(for: .milliseconds(10))
        for cut in rawCuts { cam.yield(cut) }
        try? await Task.sleep(for: .milliseconds(80))
        take.keyUp(at: Double(nPics) * 0.040)
        let stitched = await take.hints(for: TakeHintsStretch(
            map: .contiguous(0..<(nPics * 640)),
            waitLimit: .seconds(5)
        ))
        take.end()

        let got = try XCTUnwrap(stitched)
        XCTAssertEqual(got.stepOffset, 0)
        XCTAssertEqual(got.values.count, refFloats.count)
        var maxDiff: Float = 0
        for i in 0..<refFloats.count {
            maxDiff = max(maxDiff, abs(got.values[i] - refFloats[i]))
        }
        XCTAssertLessThan(maxDiff, 1e-4, "rolling epoch seam must match unsplit real Size S engine within 1e-4")
    }

    func testRealOreEyesTwentyMinuteTakeMemoryStaysFlat() async throws {
        let eyesPath = try refEyesURL("eyes-S.eyes")

        final class StreamCam: LipCameraCapturing, @unchecked Sendable {
            private final class Take: LipCameraTake, @unchecked Sendable {
                let sessionID: DictationSessionID
                let cuts: AsyncStream<LipCutFrame>
                let cont: AsyncStream<LipCutFrame>.Continuation
                init(sessionID: DictationSessionID) {
                    self.sessionID = sessionID
                    let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                    cuts = s
                    cont = c
                }
                func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot { cont.finish(); return .empty }
                func cancel() async { cont.finish() }
            }
            private let lock = NSLock()
            private var take: Take?
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                let t = Take(sessionID: session)
                lock.withLock { take = t }
                return t
            }
            func yield(_ cut: LipCutFrame) { lock.withLock { take }?.cont.yield(cut) }
            func cancelAll() {}
        }

        final class PacedEyesProxy: EyesEngineRunning, @unchecked Sendable {
            private let inner: any EyesEngineRunning
            private let lock = NSLock()
            private var _begins = 0
            private var _totalFed = 0
            var dimension: Int { inner.dimension }
            var approxUniqueFed: Int {
                lock.withLock { _totalFed - max(0, _begins - 1) * (EyesHintsPolicy.liveRolloverMarginSteps * 4) }
            }
            init(_ inner: any EyesEngineRunning) { self.inner = inner }
            func begin() -> Bool { lock.withLock { _begins += 1 }; return inner.begin() }
            func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool {
                let ok = inner.feed(pixels: pixels, seen: seen, count: count)
                if ok { lock.withLock { _totalFed += count } }
                return ok
            }
            func finish(maxSteps: Int) -> [Float]? { inner.finish(maxSteps: maxSteps) }
        }

        let liveProxy = PacedEyesProxy(try OreAdapter.openEyesEngine(at: eyesPath))
        let cam = StreamCam()
        let cfg = EyesHintsPolicy.Configuration(
            isSwitchOn: true, isPlatformSupported: true, isCameraBusyWithScreenRecording: false,
            modelHasEncoderHints: true, modelHintDimension: 256,
            eyesModelPath: eyesPath.path, isEyesModelFilePresent: true,
            keyUpWaitLimit: .seconds(2)
        )
        let src = EyesTakeSource(
            config: cfg,
            camera: cam,
            makeLiveEngine: { liveProxy },
            nowSeconds: { 0.0 }
        )
        let take = LiveEyesTakeHints(sessionID: DictationSessionID(), source: src)
        try? await Task.sleep(for: .milliseconds(10))

        // 16 distinct 88x88 patterns reused across 30,000 frames (20 minutes at 25 fps).
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        let patterns: [[UInt8]] = (0..<16).map { p in
            var buf = [UInt8](repeating: 0, count: pxPerPic)
            let base = UInt8((p * 17 + 23) & 0xFF)
            for k in 0..<pxPerPic { buf[k] = base &+ UInt8(k & 31) }
            return buf
        }

        var samplesMB: [Int: Double] = [:]
        // Stream all 20 minutes (30,000 frames) in 1-minute chunks, pacing with real-time drain.
        for minute in 1...20 {
            let startIdx = (minute - 1) * 1_500
            let endIdx = minute * 1_500
            for i in startIdx..<endIdx {
                cam.yield(LipCutFrame(
                    timestampSeconds: Double(i) * 0.040,
                    mouth88: patterns[i & 15],
                    faceSeen: true
                ))
            }
            let target = endIdx - 2
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while liveProxy.approxUniqueFed < target && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            if [2, 5, 10, 15, 20].contains(minute) {
                samplesMB[minute] = Double(physFootprintBytes()) / (1024.0 * 1024.0)
            }
        }

        take.keyUp(at: 1_200.0)
        // Ask for the final 20-second tail of the 20-minute take!
        let tail = await take.hints(for: TakeHintsStretch(
            map: .contiguous((1_180 * Self.sampleRate)..<(1_200 * Self.sampleRate)),
            waitLimit: .seconds(5)
        ))
        take.end()

        let finalHints = try XCTUnwrap(tail)
        XCTAssertTrue(finalHints.isFinal)
        XCTAssertTrue(finalHints.hasNonZeroValues)
        XCTAssertLessThanOrEqual(finalHints.totalStepCount, EyesHintsPolicy.liveRetainedFinalSteps + EyesHintsPolicy.liveRolloverPictures / 2 + 64)

        let m5 = try XCTUnwrap(samplesMB[5])
        let m20 = try XCTUnwrap(samplesMB[20])
        let growthMB = m20 - m5
        print(String(
            format: "20-min real Eyes phys_footprint (MiB): m2=%.2f m5=%.2f m10=%.2f m15=%.2f m20=%.2f (m20-m5=%+.2f MiB)",
            samplesMB[2] ?? 0, m5, samplesMB[10] ?? 0, samplesMB[15] ?? 0, m20, growthMB
        ))
        // Unbounded history + ore_eyes output over 15 min would grow >180 MiB; rolling epochs must stay flat (< 12 MiB)!
        XCTAssertLessThan(growthMB, 12.0, "20-minute take physical memory must stay flat between minute 5 and minute 20")
    }

    // MARK: - 12. Real small/ taught files: validation, pairing, quiet refusal, frozen rewind parity

    func testSmallTaughtFilesValidateShapesAndMouthEyesFrozenRewindMatchesUnsplit() async throws {
        let mouthEyes = try smallFileURL("mouth.eyes")
        let mouthI8 = try smallFileURL("mouth-i8.orhint")
        let mouthF16 = try smallFileURL("mouth-f16.orhint")

        // 1. Validate real EYES0001 header and both real ORHINT01 files (CRC32 + Voice 5.1 shapes).
        XCTAssertEqual(OreAdapter.inspectEyesDimension(at: mouthEyes), 256)
        let i8 = try XCTUnwrap(OreAdapter.inspectOrhint(at: mouthI8))
        XCTAssertEqual(i8.dModel, 1024)
        XCTAssertEqual(i8.hintDimension, 256)
        XCTAssertEqual(i8.layerCount, 12)
        XCTAssertEqual(i8.layerIndices, Array(4...15))
        XCTAssertEqual(i8.dtype, 3)

        let f16 = try XCTUnwrap(OreAdapter.inspectOrhint(at: mouthF16))
        XCTAssertEqual(f16.dModel, 1024)
        XCTAssertEqual(f16.hintDimension, 256)
        XCTAssertEqual(f16.layerCount, 12)
        XCTAssertEqual(f16.layerIndices, Array(4...15))
        XCTAssertEqual(f16.dtype, 1)

        // 2. Open real small/mouth.eyes and verify live frozen-frame retroactive rewind matches
        //    an unsplit pass where the frozen frames were marked unseen from the first frozen frame on!
        let nPics = 100 // 4.0 s = 50 steps; freeze on slots 40..<70 (30 frames = 1.2 s)
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        var refPx = [UInt8](repeating: 0, count: nPics * pxPerPic)
        var refSeen = [UInt8](repeating: 1, count: nPics)
        var streamCuts: [LipCutFrame] = []
        streamCuts.reserveCapacity(nPics)
        var frozenAnchor = [UInt8](repeating: 0, count: pxPerPic)
        for k in 0..<pxPerPic { frozenAnchor[k] = UInt8((k * 13 + 70) & 0xFF) }

        for i in 0..<nPics {
            if i >= 40 && i < 70 {
                // Frozen stream delivers identical picture; reference has unseen zeros!
                refSeen[i] = 0
                streamCuts.append(LipCutFrame(timestampSeconds: Double(i) * 0.040, mouth88: frozenAnchor, faceSeen: true))
            } else {
                var buf = [UInt8](repeating: 0, count: pxPerPic)
                let base = UInt8((i * 23 + 17) & 0xFF)
                for k in 0..<pxPerPic { buf[k] = base &+ UInt8((k * 5) & 63) }
                refPx.replaceSubrange((i * pxPerPic)..<((i + 1) * pxPerPic), with: buf)
                streamCuts.append(LipCutFrame(timestampSeconds: Double(i) * 0.040, mouth88: buf, faceSeen: true))
            }
        }

        let refEngine = try OreAdapter.openEyesEngine(at: mouthEyes)
        XCTAssertEqual(refEngine.dimension, 256)
        XCTAssertTrue(refEngine.begin())
        XCTAssertTrue(refEngine.feed(pixels: refPx, seen: refSeen, count: nPics))
        let refFloats = try XCTUnwrap(refEngine.finish(maxSteps: 50))
        XCTAssertEqual(refFloats.count, 50 * 256)

        final class StreamCam: LipCameraCapturing, @unchecked Sendable {
            private final class Take: LipCameraTake, @unchecked Sendable {
                let sessionID: DictationSessionID
                let cuts: AsyncStream<LipCutFrame>
                let cont: AsyncStream<LipCutFrame>.Continuation
                init(sessionID: DictationSessionID) {
                    self.sessionID = sessionID
                    let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                    cuts = s
                    cont = c
                }
                func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot { cont.finish(); return .empty }
                func cancel() async { cont.finish() }
            }
            private let lock = NSLock()
            private var take: Take?
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                let t = Take(sessionID: session)
                lock.withLock { take = t }
                return t
            }
            func yield(_ cut: LipCutFrame) { lock.withLock { take }?.cont.yield(cut) }
            func cancelAll() {}
        }

        let cam = StreamCam()
        let cfg = EyesHintsPolicy.Configuration(
            isSwitchOn: true, isPlatformSupported: true, isCameraBusyWithScreenRecording: false,
            modelHasEncoderHints: true, modelHintDimension: 256,
            eyesModelPath: mouthEyes.path, isEyesModelFilePresent: true,
            keyUpWaitLimit: .seconds(2)
        )
        let src = EyesTakeSource(
            config: cfg,
            camera: cam,
            makeLiveEngine: { try? OreAdapter.openEyesEngine(at: mouthEyes) },
            nowSeconds: { 0.0 }
        )
        let take = LiveEyesTakeHints(sessionID: DictationSessionID(), source: src)
        try? await Task.sleep(for: .milliseconds(10))
        for cut in streamCuts { cam.yield(cut) }
        try? await Task.sleep(for: .milliseconds(60))
        take.keyUp(at: Double(nPics) * 0.040)
        let rawGot = await take.hints(for: TakeHintsStretch(
            map: .contiguous(0..<(nPics * 640)),
            waitLimit: .seconds(3)
        ))
        let got = try XCTUnwrap(rawGot)
        take.end()

        XCTAssertEqual(got.values.count, refFloats.count)
        // Frozen steps 20..<35 (slots 40..<70) must be exact all-zero!
        for s in 20..<35 {
            XCTAssertTrue(got.values[(s * 256)..<((s + 1) * 256)].allSatisfy { $0 == 0 }, "frozen step \(s) must be zero")
        }
        var maxDiff: Float = 0
        for i in 0..<refFloats.count { maxDiff = max(maxDiff, abs(got.values[i] - refFloats[i])) }
        XCTAssertLessThan(maxDiff, 1e-4, "live frozen-camera rewind on real small/mouth.eyes must match unsplit reference")
    }

    func testEyesModelPairDiscoveryAndQuietRefusalOfWrongPairs() async throws {
        let mouthEyes = try smallFileURL("mouth.eyes")
        let mouthI8 = try smallFileURL("mouth-i8.orhint")
        let mouthF16 = try smallFileURL("mouth-f16.orhint")
        let eyesM = try refEyesURL("eyes-M.eyes")
        let clip = makeSpeechClip(seconds: 1.5)

        // Baseline plain saying.gguf text
        let baseDir = try makeModelDir(withHintDim: nil)
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let baseAdapter = OreAdapter(gpuEnabled: false)
        try await baseAdapter.loadModels(from: baseDir)
        let baseline = try await baseAdapter.transcribe(samples: clip, timestamps: true)
        await baseAdapter.unload()

        // 1. Real Voice 5.1 pair (`mouth.eyes` + `mouth-i8.orhint`, d_model=1024) beside `saying.gguf` (d_model=16)
        //    -> MUST be refused quietly; saying.gguf still loads and reads letter-for-letter as today!
        let wrongModelDir = try makeModelDir(withHintDim: nil)
        defer { try? FileManager.default.removeItem(at: wrongModelDir) }
        try FileManager.default.copyItem(atPath: mouthEyes.path, toPath: wrongModelDir.appending(path: "mouth.eyes").path)
        try FileManager.default.copyItem(atPath: mouthI8.path, toPath: wrongModelDir.appending(path: "mouth-i8.orhint").path)
        try FileManager.default.copyItem(atPath: mouthF16.path, toPath: wrongModelDir.appending(path: "mouth-f16.orhint").path)

        let wrongAdapter = OreAdapter(gpuEnabled: false)
        try await wrongAdapter.loadModels(from: wrongModelDir)
        XCTAssertFalse(wrongAdapter.hasEncoderHintsImmediately, "d_model=1024 orhint must be refused quietly for d_model=16 model")
        XCTAssertNil(wrongAdapter.resolvedEyesModelPathImmediately)
        let wrongRes = try await wrongAdapter.transcribe(samples: clip, timestamps: true)
        XCTAssertEqual(wrongRes.text, baseline.text)
        XCTAssertEqual(wrongRes.words, baseline.words)
        await wrongAdapter.unload()

        // 2. Wrong dim pair (`eyes-M.eyes` D=384 + `mouth-i8.orhint` D=256 for saying.gguf d_model=16) -> refused quietly!
        let wrongDimDir = try makeModelDir(withHintDim: nil)
        defer { try? FileManager.default.removeItem(at: wrongDimDir) }
        try FileManager.default.copyItem(atPath: eyesM.path, toPath: wrongDimDir.appending(path: "mouth.eyes").path)
        try makeORHINT01Data(dModel: 16, hintDim: 256).write(to: wrongDimDir.appending(path: "mouth-i8.orhint"))

        let dimAdapter = OreAdapter(gpuEnabled: false)
        try await dimAdapter.loadModels(from: wrongDimDir)
        XCTAssertFalse(dimAdapter.hasEncoderHintsImmediately, "D=384 eyes paired with D=256 orhint must be refused quietly")
        XCTAssertNil(dimAdapter.resolvedEyesModelPathImmediately)
        await dimAdapter.unload()

        // 3. Corrupt orhint in Models/Eyes/ -> refused quietly!
        let modelsRootCorrupt = try makeTempDir("models-corrupt")
        defer { try? FileManager.default.removeItem(at: modelsRootCorrupt) }
        let engCorrupt = modelsRootCorrupt.appending(path: "parakeet/rev1/engine", directoryHint: .isDirectory)
        let eyesCorrupt = modelsRootCorrupt.appending(path: "Eyes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: engCorrupt, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: eyesCorrupt, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try sayingGGUFURL(), to: engCorrupt.appending(path: "saying.gguf"))
        try FileManager.default.copyItem(atPath: mouthEyes.path, toPath: eyesCorrupt.appending(path: "mouth.eyes").path)
        try Data("ORHINT01CORRUPT!".utf8).write(to: eyesCorrupt.appending(path: "mouth-i8.orhint"))

        let corruptAdapter = OreAdapter(gpuEnabled: false)
        try await corruptAdapter.loadModels(from: engCorrupt)
        XCTAssertFalse(corruptAdapter.hasEncoderHintsImmediately)
        XCTAssertNil(corruptAdapter.resolvedEyesModelPathImmediately)
        await corruptAdapter.unload()

        // 4. Valid pair inside app's `Models/Eyes/` (3 levels up from `Models/parakeet/rev1/engine/`) ->
        //    discovered automatically and attached cleanly!
        let modelsRootGood = try makeTempDir("models-good")
        defer { try? FileManager.default.removeItem(at: modelsRootGood) }
        let engGood = modelsRootGood.appending(path: "parakeet/rev1/engine", directoryHint: .isDirectory)
        let eyesGood = modelsRootGood.appending(path: "Eyes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: engGood, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: eyesGood, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try sayingGGUFURL(), to: engGood.appending(path: "saying.gguf"))
        try FileManager.default.copyItem(atPath: mouthEyes.path, toPath: eyesGood.appending(path: "mouth.eyes").path)
        try makeORHINT01Data(dModel: 16, hintDim: 256).write(to: eyesGood.appending(path: "mouth-i8.orhint"))

        let goodAdapter = OreAdapter(gpuEnabled: false)
        try await goodAdapter.loadModels(from: engGood)
        XCTAssertTrue(goodAdapter.hasEncoderHintsImmediately)
        XCTAssertEqual(goodAdapter.encoderHintDimensionImmediately, 256)
        XCTAssertEqual(goodAdapter.resolvedEyesModelPathImmediately?.path, eyesGood.appending(path: "mouth.eyes").path)
        await goodAdapter.unload()
    }

    // MARK: - 14. Round 4: en75 files headers, dimensions, SHA-256 checksums, 122-word sync & pre_x reuse parity

    func testEn75FilesHeadersDimensionsChecksumsAndPreEncodeReuseParity() async throws {
        let base: URL
        if let custom = ProcessInfo.processInfo.environment["OPENRAMBLE_EN75_DIR"], !custom.isEmpty {
            base = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            base = repoRootURL().deletingLastPathComponent().appending(path: "en75", directoryHint: .isDirectory)
        }
        let eyesURL = base.appending(path: "mouth.eyes")
        let orhintURL = base.appending(path: "mouth-i8.orhint")
        guard FileManager.default.fileExists(atPath: eyesURL.path),
              FileManager.default.fileExists(atPath: orhintURL.path) else {
            throw XCTSkip("en75 files not found at \(base.path)")
        }

        // Exact sizes & SHA-256 digests from en75/FOR-APP.md
        let eyesData = try Data(contentsOf: eyesURL)
        let orhintData = try Data(contentsOf: orhintURL)
        XCTAssertEqual(eyesData.count, 14_531_456)
        XCTAssertEqual(sha256Hex(eyesData), "e016f6c49935a3f3af32d2560b155bf0e37e798e8293004c8e15d30d44f70960")
        XCTAssertEqual(orhintData.count, 3_195_136)
        XCTAssertEqual(sha256Hex(orhintData), "f1ed118b02e61f5fd0b622a22191eef7758c49c15281c1481299c862193bdb10")

        // Headers & dimensions
        let eyesPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(eyesURL.path))
        let orhintPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(orhintURL.path))
        XCTAssertEqual(OreAdapter.inspectEyesDimension(at: eyesPath), 256)
        let info = try XCTUnwrap(OreAdapter.inspectOrhint(at: orhintPath))
        XCTAssertEqual(info.dModel, 1024)
        XCTAssertEqual(info.hintDimension, 256)
        XCTAssertEqual(info.layerCount, 12)
        XCTAssertEqual(info.layerIndices, Array(0..<12))
        XCTAssertEqual(info.dtype, 3)

        // Real en75/mouth.eyes runs cleanly & Reading 1 -> Reading 2 pre_x reuse on OreAdapter preserves exact zero-hints parity
        let eyes = try OreAdapter.openEyesEngine(at: eyesPath)
        XCTAssertEqual(eyes.dimension, 256)
        XCTAssertTrue(eyes.begin())
        let px = [UInt8](repeating: 120, count: 4 * EyesTakeTimeline.pixelsPerPicture)
        XCTAssertTrue(eyes.feed(pixels: px, seen: [1, 1, 1, 1], count: 4))
        let out = try XCTUnwrap(eyes.finish(maxSteps: 4))
        XCTAssertEqual(out.count, 2 * 256)
        XCTAssertTrue(out.allSatisfy(\.isFinite))

        let dir = try makeModelDir(withHintDim: 256)
        defer { try? FileManager.default.removeItem(at: dir) }
        let adapter = OreAdapter(gpuEnabled: false)
        try await adapter.loadModels(from: dir)
        let clip = makeSpeechClip(seconds: 2.0)
        let r1 = try await adapter.transcribe(samples: clip, timestamps: true)
        let zeroHints = EncoderHints(
            takeID: DictationSessionID(), revision: 1, dimension: 256,
            values: [Float](repeating: 0, count: 25 * 256), stepOffset: 0,
            stepCount: 25, hasNonZeroValues: true
        )
        let r2 = try await adapter.transcribe(samples: clip, timestamps: true, speakerConditioning: nil, encoderHints: zeroHints)
        XCTAssertEqual(r2.text, r1.text)
        XCTAssertEqual(r2.words, r1.words)
        let r2Stats = await adapter.encoderHintStats()
        XCTAssertEqual(r2Stats.setCalls, 1)
        await adapter.unload()
    }

    // MARK: - 15. Env-gated live test with real Voice 5.1 + real en75 files

    func testLiveVoice51WithEn75FilesWhenEnvSet() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let modelDirPath = env["OPENRAMBLE_TEST_MODEL_DIR"], !modelDirPath.isEmpty,
              let eyesDirPath = env["OPENRAMBLE_TEST_EYES_DIR"], !eyesDirPath.isEmpty else {
            throw XCTSkip("Set OPENRAMBLE_TEST_MODEL_DIR and OPENRAMBLE_TEST_EYES_DIR to run live Voice 5.1 + en75 test")
        }

        let eyesDir = URL(fileURLWithPath: eyesDirPath, isDirectory: true)
        let eyesURL = eyesDir.appending(path: "mouth.eyes")
        let orhintURL = eyesDir.appending(path: "mouth-i8.orhint")
        let eyesPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(eyesURL.path))
        let orhintPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(orhintURL.path))

        // 1. Validate headers, dimensions, CRC32, and SHA-256 checksums.
        let eyesData = try Data(contentsOf: eyesURL)
        let orhintData = try Data(contentsOf: orhintURL)
        XCTAssertEqual(eyesData.count, 14_531_456, "mouth.eyes size mismatch")
        XCTAssertEqual(sha256Hex(eyesData), "e016f6c49935a3f3af32d2560b155bf0e37e798e8293004c8e15d30d44f70960")
        XCTAssertEqual(orhintData.count, 3_195_136, "mouth-i8.orhint size mismatch")
        XCTAssertEqual(sha256Hex(orhintData), "f1ed118b02e61f5fd0b622a22191eef7758c49c15281c1481299c862193bdb10")
        XCTAssertEqual(OreAdapter.inspectEyesDimension(at: eyesPath), 256)
        let info = try XCTUnwrap(OreAdapter.inspectOrhint(at: orhintPath))
        XCTAssertEqual(info.dModel, 1024)
        XCTAssertEqual(info.hintDimension, 256)
        XCTAssertEqual(info.layerCount, 12)
        XCTAssertEqual(info.layerIndices, Array(0..<12))
        XCTAssertEqual(info.dtype, 3)

        // 2. Stage a read-only symlink pairing directory without mutating either source directory.
        let staged = try makeTempDir("live-v51-en75")
        defer { try? FileManager.default.removeItem(at: staged) }
        let modelDir = URL(fileURLWithPath: modelDirPath, isDirectory: true)
        let fm = FileManager.default
        for item in try fm.contentsOfDirectory(at: modelDir, includingPropertiesForKeys: nil) {
            let name = item.lastPathComponent
            if name == "mouth.eyes" || name == "mouth-i8.orhint" || name == "mouth-f16.orhint" { continue }
            try fm.createSymbolicLink(at: staged.appending(path: name), withDestinationURL: item)
        }
        try fm.createSymbolicLink(at: staged.appending(path: "mouth.eyes"), withDestinationURL: eyesURL)
        try fm.createSymbolicLink(at: staged.appending(path: "mouth-i8.orhint"), withDestinationURL: orhintURL)

        // 3. Load real Voice 5.1 paired with en75 and verify zero hints == no hints letter-for-letter.
        let adapter = OreAdapter(gpuEnabled: true)
        try await adapter.loadModels(from: staged)
        XCTAssertTrue(adapter.hasEncoderHintsImmediately, "Voice 5.1 must pair cleanly with en75/mouth-i8.orhint")
        XCTAssertEqual(adapter.encoderHintDimensionImmediately, 256)

        let clip: [Float]
        let publicClipURL = repoRootURL().appending(path: "web/ramble/tests/inaugural.wav")
        if let clipPath = env["OPENRAMBLE_TEST_CLIP"], !clipPath.isEmpty {
            clip = try readMono16kWAV(at: URL(fileURLWithPath: clipPath))
        } else if fm.fileExists(atPath: publicClipURL.path) {
            clip = try readMono16kWAV(at: publicClipURL)
        } else {
            clip = makeSpeechClip(seconds: 4.0)
        }

        let withoutHints = try await adapter.transcribe(samples: clip, timestamps: true)
        XCTAssertFalse(withoutHints.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "live Voice 5.1 should produce non-empty text on public clip")
        let stepCount = max(1, (clip.count + 1_279) / 1_280)
        // Force an actual all-zero hints upload into the engine (`hasNonZeroValues: true`) so
        // the ORHINT01 projection layers execute on 0.0 inputs and prove bit-exact letter parity!
        let allZeroHints = EncoderHints(
            takeID: DictationSessionID(),
            revision: 1,
            dimension: 256,
            values: [Float](repeating: 0.0, count: stepCount * 256),
            stepOffset: 0,
            stepCount: stepCount,
            hasNonZeroValues: true
        )
        let withZeroHints = try await adapter.transcribe(
            samples: clip,
            timestamps: true,
            speakerConditioning: nil,
            encoderHints: allZeroHints
        )
        XCTAssertEqual(withZeroHints.text, withoutHints.text, "all-zero hints must match no-hints text letter-for-letter")
        XCTAssertEqual(withZeroHints.words, withoutHints.words, "all-zero hints must match no-hints words")
        let stats = await adapter.encoderHintStats()
        XCTAssertEqual(stats.setCalls, 1, "zero-hint check must actually exercise ore_session_set_hints")
        await adapter.unload()
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func readMono16kWAV(at url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        guard data.count > 44, String(data: data[0..<4], encoding: .ascii) == "RIFF" else {
            throw ASREngineError.unsupportedAudioFormat("expected RIFF WAV at \(url.path)")
        }
        var offset = 12
        while offset + 8 <= data.count {
            let id = String(data: data[offset..<(offset + 4)], encoding: .ascii) ?? ""
            let size = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self).littleEndian })
            offset += 8
            if id == "data" {
                let end = min(data.count, offset + size)
                let count = (end - offset) / 2
                var out = [Float](repeating: 0, count: count)
                data.withUnsafeBytes { raw in
                    for i in 0..<count {
                        let s = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset + i * 2, as: Int16.self))
                        out[i] = Float(s) / 32768.0
                    }
                }
                return out
            }
            offset += size + (size & 1)
        }
        throw ASREngineError.unsupportedAudioFormat("missing data chunk in \(url.path)")
    }
}

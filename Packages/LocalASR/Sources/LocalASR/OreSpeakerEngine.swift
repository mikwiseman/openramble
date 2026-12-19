import DictationCore
import Foundation
import ORE

/// Target-Speaker FastConformer conditioning inputs (enrolled 256-d owner
/// embedding + row-major `[steps * 4]` 80 ms FDDT features) for one take.
public struct SpeakerConditioning: Sendable, Equatable {
    public let ownerEmbedding: [Float]
    public let fddt: [Float]
    public let steps: Int

    public init?(ownerEmbedding: [Float], fddt: [Float] = []) {
        guard ownerEmbedding.count == Int(ORE_SPEAKER_DIM),
              ownerEmbedding.allSatisfy(\.isFinite),
              fddt.count.isMultiple(of: Int(ORE_SPEAKER_FDDT_DIM)),
              fddt.allSatisfy(\.isFinite) else {
            return nil
        }
        self.ownerEmbedding = ownerEmbedding
        self.fddt = fddt
        self.steps = fddt.count / Int(ORE_SPEAKER_FDDT_DIM)
    }

    private init(validatedEmbedding: [Float], fddt: [Float], steps: Int) {
        self.ownerEmbedding = validatedEmbedding
        self.fddt = fddt
        self.steps = steps
    }

    /// Slices the 80 ms (`1280`-sample) FDDT rows covering sample range
    /// `[startSample, endSample)` of the full recording.
    public func sliced(startSample: Int, endSample: Int) -> SpeakerConditioning {
        guard steps > 0, endSample > startSample else {
            return SpeakerConditioning(validatedEmbedding: ownerEmbedding, fddt: [], steps: 0)
        }
        let step = Int(ORE_SPEAKER_STEP_SAMPLES)
        let dim = Int(ORE_SPEAKER_FDDT_DIM)
        let t0 = max(0, min(steps - 1, startSample / step))
        let t1 = max(t0 + 1, min(steps, (endSample + step - 1) / step))
        let slice = Array(fddt[(t0 * dim)..<(t1 * dim)])
        return SpeakerConditioning(validatedEmbedding: ownerEmbedding, fddt: slice, steps: t1 - t0)
    }
}

/// Native C11 variable-length WeSpeaker ResNet34-LM speaker embedder and dense
/// scanner backed by `engine/src/ore_speaker.c`.
///
/// Reads the pinned 7,243,904-byte `weight.bin` (already shipped inside the
/// optional `wespeaker_v2.mlmodelc` bundle) via read-only `mmap` with strict
/// SHA-256 verification before parsing, zero CoreML 10 s tiling, 2.0 s
/// sliding-window CMVN on dense scans, and bit-exact multi-threaded execution.
public actor OreSpeakerEngine {
    /// Owns one `ore_speaker *` C handle and closes it deterministically.
    private final class Handle: @unchecked Sendable {
        let pointer: OpaquePointer

        init(_ pointer: OpaquePointer) {
            self.pointer = pointer
        }

        deinit {
            ore_speaker_close(pointer)
        }
    }

    public static let expectedWeightBytes = Int(ORE_SPEAKER_WEIGHT_BYTES)
    public static let embeddingDimension = Int(ORE_SPEAKER_DIM)
    public static let minimumSamples = Int(ORE_SPEAKER_MIN_SAMPLES)
    public static let fddtDimension = Int(ORE_SPEAKER_FDDT_DIM)
    public static let maxPrototypes = Int(ORE_SPEAKER_MAX_PROTOS)

    private var loadedHandle: Handle?
    private var loadedPath: String?
    private var rejectedPath: String?
    private var rejectedModifiedAt: Date?

    public init() {}

    /// Locates the pinned `weight.bin` inside `modelDirectory` without touching
    /// the network or reading file contents into Swift memory.
    public static func weightFileURL(in modelDirectory: URL) -> URL? {
        let candidates = [
            modelDirectory
                .appending(path: "wespeaker_v2.mlmodelc", directoryHint: .isDirectory)
                .appending(path: "weights", directoryHint: .isDirectory)
                .appending(path: "weight.bin", directoryHint: .notDirectory),
            modelDirectory.appending(path: "weight.bin", directoryHint: .notDirectory),
        ]
        let fm = FileManager.default
        for url in candidates {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber,
                  size.intValue == expectedWeightBytes else {
                continue
            }
            return url
        }
        return nil
    }

    /// Pre-loads and SHA-256-verifies `weight.bin` in the background.
    public func warm(modelDirectory: URL) {
        _ = ensureHandle(modelDirectory: modelDirectory)
    }

    /// Releases the loaded speaker engine and its scratch buffers.
    public func unload() {
        loadedHandle = nil
        loadedPath = nil
        rejectedPath = nil
        rejectedModifiedAt = nil
    }

    /// Extracts one isolated variable-length L2-normalized 256-dim speaker
    /// embedding (`cmvn_frames = 0`: `ORE_SPEAKER_DEFAULT_CMVN = 200`, 2.0 s
    /// sliding-window CMVN, zero cross-clip bleed).
    public func voiceEmbedding(samples: [Float], modelDirectory: URL) -> [Float]? {
        guard samples.count >= Self.minimumSamples,
              samples.count <= Int(ORE_SPEAKER_MAX_SAMPLES),
              let handle = ensureHandle(modelDirectory: modelDirectory) else {
            return nil
        }
        var out = [Float](repeating: 0, count: Self.embeddingDimension)
        let rc: ore_status = samples.withUnsafeBufferPointer { pcm in
            guard let base = pcm.baseAddress else { return ORE_ERR_INVALID }
            return out.withUnsafeMutableBufferPointer { dst in
                guard let outBase = dst.baseAddress else { return ORE_ERR_INVALID }
                return ore_speaker_embed(handle.pointer, base, Int32(samples.count), 0, outBase)
            }
        }
        guard rc == ORE_OK, out.allSatisfy(\.isFinite) else { return nil }
        return SpeakerClustering.l2Normalize(out)
    }

    /// Runs ONE variable-length ResNet34 pass with 2.0 s sliding-window CMVN
    /// (`ORE_SPEAKER_DEFAULT_CMVN = 200`) and returns whole-clip similarity plus
    /// the dense 80 ms sliding-window (`1.28 s`) owner similarity curve.
    public func voiceScan(
        samples: [Float],
        against voiceprint: [Float],
        modelDirectory: URL
    ) -> VoiceLockSpeakerScan? {
        guard samples.count >= Self.minimumSamples,
              samples.count <= Int(ORE_SPEAKER_MAX_SAMPLES),
              voiceprint.count == Self.embeddingDimension,
              let target = SpeakerClustering.l2Normalize(voiceprint),
              let handle = ensureHandle(modelDirectory: modelDirectory) else {
            return nil
        }

        let maxSteps = max(16, samples.count / Int(ORE_SPEAKER_STEP_SAMPLES) + 8)
        var wholeSim: Float = 0
        var curve = [Float](repeating: 0, count: maxSteps)
        var actualSteps: Int32 = 0

        let rc: ore_status = samples.withUnsafeBufferPointer { pcm in
            guard let pcmBase = pcm.baseAddress else { return ORE_ERR_INVALID }
            return target.withUnsafeBufferPointer { owner in
                guard let ownerBase = owner.baseAddress else { return ORE_ERR_INVALID }
                return curve.withUnsafeMutableBufferPointer { dst in
                    guard let curveBase = dst.baseAddress else { return ORE_ERR_INVALID }
                    return ore_speaker_scan(
                        handle.pointer,
                        pcmBase,
                        Int32(samples.count),
                        ownerBase,
                        Int32(ORE_SPEAKER_DEFAULT_CMVN),
                        Int32(ORE_SPEAKER_DEFAULT_WIN),
                        &wholeSim,
                        curveBase,
                        Int32(maxSteps),
                        &actualSteps
                    )
                }
            }
        }

        let count = min(Int(actualSteps), maxSteps)
        guard rc == ORE_OK, count > 0, wholeSim.isFinite else { return nil }
        let steps = Array(curve.prefix(count))
        guard steps.allSatisfy(\.isFinite) else { return nil }
        return VoiceLockSpeakerScan(wholeSimilarity: wholeSim, stepSimilarities: steps)
    }

    /// Runs ONE variable-length ResNet34 pass and scores each 80 ms step as
    /// `max_k cos(e(t), prototypes[k])` across `1...maxPrototypes` L2-normalized
    /// 256-dim embeddings. `prototypes.count == 1` delegates bit-identically to
    /// `voiceScan(samples:against:modelDirectory:)`.
    public func voiceScan(
        samples: [Float],
        againstPrototypes prototypes: [[Float]],
        modelDirectory: URL
    ) -> VoiceLockSpeakerScan? {
        guard !prototypes.isEmpty else { return nil }
        if prototypes.count == 1 {
            return voiceScan(samples: samples, against: prototypes[0], modelDirectory: modelDirectory)
        }
        guard samples.count >= Self.minimumSamples,
              samples.count <= Int(ORE_SPEAKER_MAX_SAMPLES),
              let flat = Self.flattenPrototypes(prototypes),
              let handle = ensureHandle(modelDirectory: modelDirectory) else {
            return nil
        }

        let nProtos = flat.count / Self.embeddingDimension
        let maxSteps = max(16, samples.count / Int(ORE_SPEAKER_STEP_SAMPLES) + 8)
        var wholeSim: Float = 0
        var curve = [Float](repeating: 0, count: maxSteps)
        var actualSteps: Int32 = 0

        let rc: ore_status = samples.withUnsafeBufferPointer { pcm in
            guard let pcmBase = pcm.baseAddress else { return ORE_ERR_INVALID }
            return flat.withUnsafeBufferPointer { protoBuf in
                guard let protoBase = protoBuf.baseAddress else { return ORE_ERR_INVALID }
                return curve.withUnsafeMutableBufferPointer { dst in
                    guard let curveBase = dst.baseAddress else { return ORE_ERR_INVALID }
                    return ore_speaker_scan_multi(
                        handle.pointer,
                        pcmBase,
                        Int32(samples.count),
                        protoBase,
                        Int32(nProtos),
                        Int32(ORE_SPEAKER_DEFAULT_CMVN),
                        Int32(ORE_SPEAKER_DEFAULT_WIN),
                        &wholeSim,
                        curveBase,
                        Int32(maxSteps),
                        &actualSteps
                    )
                }
            }
        }

        let count = min(Int(actualSteps), maxSteps)
        guard rc == ORE_OK, count > 0, wholeSim.isFinite else { return nil }
        let steps = Array(curve.prefix(count))
        guard steps.allSatisfy(\.isFinite) else { return nil }
        return VoiceLockSpeakerScan(wholeSimilarity: wholeSim, stepSimilarities: steps)
    }

    /// Runs ONE variable-length ResNet34 pass (2.0 s sliding-window CMVN) and
    /// computes row-major `[T * 4]` 80 ms FDDT features (`[sim_short, sim_long,
    /// rel_energy, voiced]`) for native `TS-FastConformer` conditioning.
    public func buildFDDT(
        samples: [Float],
        against voiceprint: [Float],
        modelDirectory: URL
    ) -> [Float]? {
        guard !samples.isEmpty,
              samples.count <= Int(ORE_SPEAKER_MAX_SAMPLES),
              voiceprint.count == Self.embeddingDimension,
              let target = SpeakerClustering.l2Normalize(voiceprint),
              let handle = ensureHandle(modelDirectory: modelDirectory) else {
            return nil
        }

        var maxSteps = max(16, samples.count / Int(ORE_SPEAKER_STEP_SAMPLES) + 8)
        var buffer = [Float](repeating: 0, count: maxSteps * Self.fddtDimension)
        var actualSteps: Int32 = 0

        func runBuild(dst: inout [Float], cap: Int) -> ore_status {
            samples.withUnsafeBufferPointer { pcm in
                guard let pcmBase = pcm.baseAddress else { return ORE_ERR_INVALID }
                return target.withUnsafeBufferPointer { owner in
                    guard let ownerBase = owner.baseAddress else { return ORE_ERR_INVALID }
                    return dst.withUnsafeMutableBufferPointer { out in
                        guard let outBase = out.baseAddress else { return ORE_ERR_INVALID }
                        return ore_speaker_build_fddt(
                            handle.pointer,
                            pcmBase,
                            Int32(samples.count),
                            ownerBase,
                            outBase,
                            Int32(cap),
                            &actualSteps
                        )
                    }
                }
            }
        }

        var rc = runBuild(dst: &buffer, cap: maxSteps)
        if rc == ORE_OK, Int(actualSteps) > maxSteps {
            maxSteps = Int(actualSteps)
            buffer = [Float](repeating: 0, count: maxSteps * Self.fddtDimension)
            rc = runBuild(dst: &buffer, cap: maxSteps)
        }
        guard rc == ORE_OK, actualSteps >= 0 else { return nil }
        let count = min(Int(actualSteps), maxSteps) * Self.fddtDimension
        let result = Array(buffer.prefix(count))
        guard result.allSatisfy(\.isFinite) else { return nil }
        return result
    }

    /// Runs ONE variable-length ResNet34 pass (2.0 s sliding-window CMVN) and
    /// computes row-major `[T * 4]` 80 ms FDDT features with `sim_short(t)` and
    /// `sim_long(t)` max-pooled across `1...maxPrototypes` normalized prototypes.
    /// `prototypes.count == 1` delegates bit-identically to the legacy single-proto path.
    public func buildFDDT(
        samples: [Float],
        againstPrototypes prototypes: [[Float]],
        modelDirectory: URL
    ) -> [Float]? {
        guard !prototypes.isEmpty else { return nil }
        if prototypes.count == 1 {
            return buildFDDT(samples: samples, against: prototypes[0], modelDirectory: modelDirectory)
        }
        guard !samples.isEmpty,
              samples.count <= Int(ORE_SPEAKER_MAX_SAMPLES),
              let flat = Self.flattenPrototypes(prototypes),
              let handle = ensureHandle(modelDirectory: modelDirectory) else {
            return nil
        }

        let nProtos = flat.count / Self.embeddingDimension
        var maxSteps = max(16, samples.count / Int(ORE_SPEAKER_STEP_SAMPLES) + 8)
        var buffer = [Float](repeating: 0, count: maxSteps * Self.fddtDimension)
        var actualSteps: Int32 = 0

        func runBuild(dst: inout [Float], cap: Int) -> ore_status {
            samples.withUnsafeBufferPointer { pcm in
                guard let pcmBase = pcm.baseAddress else { return ORE_ERR_INVALID }
                return flat.withUnsafeBufferPointer { protoBuf in
                    guard let protoBase = protoBuf.baseAddress else { return ORE_ERR_INVALID }
                    return dst.withUnsafeMutableBufferPointer { out in
                        guard let outBase = out.baseAddress else { return ORE_ERR_INVALID }
                        return ore_speaker_build_fddt_multi(
                            handle.pointer,
                            pcmBase,
                            Int32(samples.count),
                            protoBase,
                            Int32(nProtos),
                            outBase,
                            Int32(cap),
                            &actualSteps
                        )
                    }
                }
            }
        }

        var rc = runBuild(dst: &buffer, cap: maxSteps)
        if rc == ORE_OK, Int(actualSteps) > maxSteps {
            maxSteps = Int(actualSteps)
            buffer = [Float](repeating: 0, count: maxSteps * Self.fddtDimension)
            rc = runBuild(dst: &buffer, cap: maxSteps)
        }
        guard rc == ORE_OK, actualSteps >= 0 else { return nil }
        let count = min(Int(actualSteps), maxSteps) * Self.fddtDimension
        let result = Array(buffer.prefix(count))
        guard result.allSatisfy(\.isFinite) else { return nil }
        return result
    }

    /// Builds `SpeakerConditioning` for a `VoiceLockProfile`: passes the
    /// L2-normalized centroid (`profile.embedding`) to global FiLM and all
    /// `K` active prototypes (`profile.prototypeEmbeddings`) to 80 ms FDDT
    /// (`ore_speaker_build_fddt_multi` when `K > 1`, bit-identical `K = 1` fallback).
    public func buildConditioning(
        samples: [Float],
        profile: VoiceLockProfile,
        modelDirectory: URL
    ) -> SpeakerConditioning? {
        guard let centroid = SpeakerClustering.l2Normalize(profile.embedding),
              centroid.count == Self.embeddingDimension else {
            return nil
        }
        let prototypes = profile.prototypeEmbeddings
        guard !prototypes.isEmpty,
              let fddt = buildFDDT(samples: samples, againstPrototypes: prototypes, modelDirectory: modelDirectory) else {
            return nil
        }
        return SpeakerConditioning(ownerEmbedding: centroid, fddt: fddt)
    }

    private static func flattenPrototypes(_ prototypes: [[Float]]) -> [Float]? {
        guard !prototypes.isEmpty, prototypes.count <= maxPrototypes else { return nil }
        var flat: [Float] = []
        flat.reserveCapacity(prototypes.count * embeddingDimension)
        for proto in prototypes {
            guard proto.count == embeddingDimension,
                  let normalized = SpeakerClustering.l2Normalize(proto) else {
                return nil
            }
            flat.append(contentsOf: normalized)
        }
        return flat
    }

    private func ensureHandle(modelDirectory: URL) -> Handle? {
        guard let url = Self.weightFileURL(in: modelDirectory) else { return nil }
        let path = url.path
        if loadedPath == path, let loadedHandle {
            return loadedHandle
        }
        let modifiedAt = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        if rejectedPath == path, rejectedModifiedAt == modifiedAt {
            return nil
        }
        var err: UnsafePointer<CChar>?
        guard let raw = path.withCString({ cPath in
            ore_speaker_open(cPath, 0, &err)
        }) else {
            rejectedPath = path
            rejectedModifiedAt = modifiedAt
            return nil
        }
        let boxed = Handle(raw)
        loadedHandle = boxed
        loadedPath = path
        rejectedPath = nil
        rejectedModifiedAt = nil
        return boxed
    }
}

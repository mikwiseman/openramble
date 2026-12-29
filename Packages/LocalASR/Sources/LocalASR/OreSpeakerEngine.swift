import DictationCore
import Foundation
import ORE

/// Target-Speaker FastConformer conditioning inputs (enrolled 256-d owner
/// embedding + row-major `[steps * 4]` 80 ms FDDT features) for one take.
public struct SpeakerConditioning: Sendable, Equatable {
    public let ownerEmbedding: [Float]
    public let fddt: [Float]
    public let steps: Int
    /// Optional 80 ms raw long-window spoken vs whispered likeness rows used
    /// by `WhisperMode`. Empty when the profile has no whispered mark.
    public let whisperSteps: [WhisperMode.Step]
    /// The voice of the whole clip, out of the same pass (`voiceEmbedding`).
    /// Empty where it isn't known, and in a slice.
    public var wholeVoice: [Float] = []
    /// How well the owner is heard where the clip is loudest (`EyesDoor.score`).
    /// Nothing in a slice.
    public var eyesDoor: Float?
    /// Whether the owner whispers, or the rows were made with the whispered mark.
    public var usedWhisperedMark = false
    /// Where there are no rows because nobody has looked at the voices of the sound yet.
    var look: VoiceLook?
    /// Utterance-level cosine likeness of `wholeVoice` to the owner's spoken
    /// mark(s) (excluding `.whispered`), or `nil` when `wholeVoice` is absent.
    public var spokenWholeSimilarity: Float?

    public init?(
        ownerEmbedding: [Float],
        fddt: [Float] = [],
        whisperSteps: [WhisperMode.Step] = []
    ) {
        guard ownerEmbedding.count == Int(ORE_SPEAKER_DIM),
              ownerEmbedding.allSatisfy(\.isFinite),
              fddt.count.isMultiple(of: Int(ORE_SPEAKER_FDDT_DIM)),
              fddt.allSatisfy(\.isFinite) else {
            return nil
        }
        self.ownerEmbedding = ownerEmbedding
        self.fddt = fddt
        self.steps = fddt.count / Int(ORE_SPEAKER_FDDT_DIM)
        self.whisperSteps = whisperSteps
    }

    private init(
        validatedEmbedding: [Float],
        fddt: [Float],
        steps: Int,
        whisperSteps: [WhisperMode.Step]
    ) {
        self.ownerEmbedding = validatedEmbedding
        self.fddt = fddt
        self.steps = steps
        self.whisperSteps = whisperSteps
    }

    /// How near the voice of the whole take comes to the nearest of
    /// `prototypes`, as the cleaner compares two sounds. Nothing where the pass
    /// left no voice.
    public func likeness(to prototypes: [[Float]]) -> Float? {
        wholeVoice.isEmpty ? nil : OreSpeakerEngine.likeness(of: wholeVoice, to: prototypes)
    }

    /// Slices the 80 ms (`1280`-sample) FDDT rows covering sample range
    /// `[startSample, endSample)` of the full recording.
    public func sliced(startSample: Int, endSample: Int) -> SpeakerConditioning {
        guard steps > 0, endSample > startSample else {
            return SpeakerConditioning(
                validatedEmbedding: ownerEmbedding, fddt: [], steps: 0, whisperSteps: []
            )
        }
        let step = Int(ORE_SPEAKER_STEP_SAMPLES)
        let dim = Int(ORE_SPEAKER_FDDT_DIM)
        let t0 = max(0, min(steps - 1, startSample / step))
        let t1 = max(t0 + 1, min(steps, (endSample + step - 1) / step))
        let rows = (t0 * dim)..<(t1 * dim)
        let whisperSlice = whisperSteps.count >= t1 ? Array(whisperSteps[t0..<t1]) : []
        return SpeakerConditioning(
            validatedEmbedding: ownerEmbedding,
            fddt: Array(fddt[rows]),
            steps: t1 - t0,
            whisperSteps: whisperSlice
        )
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
    final class Handle: @unchecked Sendable {
        private let pointer: OpaquePointer
        private let lock = NSLock()

        init(_ pointer: OpaquePointer) {
            self.pointer = pointer
        }

        /// One at a time: a second recognizer borrows it (`VoiceLook`).
        func use<Result>(_ body: (OpaquePointer) -> Result) -> Result { lock.withLock { body(pointer) } }

        deinit {
            ore_speaker_close(pointer)
        }
    }

    public static let expectedWeightBytes = Int(ORE_SPEAKER_WEIGHT_BYTES)
    public static let embeddingDimension = Int(ORE_SPEAKER_DIM)
    public static let minimumSamples = Int(ORE_SPEAKER_MIN_SAMPLES)
    public static let fddtDimension = Int(ORE_SPEAKER_FDDT_DIM)
    public static let maxPrototypes = Int(ORE_SPEAKER_MAX_PROTOS)
    public static let whisperedHandicap: Float = ORE_SPEAKER_WHISPERED_HANDICAP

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

    /// Returns the loaded `ore_speaker *` handle for another `LocalASR` bridge
    /// (such as `OreWhisperOwner`), one caller at a time via `Handle.use`.
    func speakerHandle(modelDirectory: URL) -> Handle? {
        ensureHandle(modelDirectory: modelDirectory)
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
                return handle.use { ore_speaker_embed($0, base, Int32(samples.count), 0, outBase) }
            }
        }
        guard rc == ORE_OK, out.allSatisfy(\.isFinite) else { return nil }
        return SpeakerClustering.l2Normalize(out)
    }

    /// Counts voiced, single-speaker, and mixed-speaker 80 ms steps in
    /// `samples` without any enrolled voiceprint (`ore_speaker_count_voices`).
    /// Keeps only the three counts and discards the voice embeddings.
    public func countVoices(samples: [Float], modelDirectory: URL) -> SpeakerVoiceCounts? {
        guard samples.count >= Self.minimumSamples,
              samples.count <= Int(ORE_SPEAKER_MAX_SAMPLES),
              let handle = ensureHandle(modelDirectory: modelDirectory) else {
            return nil
        }
        var raw = ore_speaker_voices()
        let rc: ore_status = samples.withUnsafeBufferPointer { pcm in
            guard let base = pcm.baseAddress else { return ORE_ERR_INVALID }
            return handle.use { ore_speaker_count_voices($0, base, Int32(samples.count), &raw) }
        }
        guard rc == ORE_OK else { return nil }
        return SpeakerVoiceCounts(
            voiced: Int(raw.voiced),
            one: Int(raw.one),
            mixed: Int(raw.mixed)
        )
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
                    return handle.use {
                        ore_speaker_scan(
                            $0,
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
        }

        let count = min(Int(actualSteps), maxSteps)
        guard rc == ORE_OK, count > 0, wholeSim.isFinite else { return nil }
        let steps = Array(curve.prefix(count))
        guard steps.allSatisfy(\.isFinite) else { return nil }
        return VoiceLockSpeakerScan(wholeSimilarity: wholeSim, stepSimilarities: steps)
    }

    /// Runs ONE variable-length ResNet34 pass with per-mark handicaps
    /// (`ore_speaker_scan_marks`). When there is one mark with zero handicap,
    /// delegates bit-identically to the single-mark `voiceScan`.
    public func voiceScan(
        samples: [Float],
        againstPrototypes prototypes: [[Float]],
        handicaps: [Float]? = nil,
        modelDirectory: URL
    ) -> VoiceLockSpeakerScan? {
        guard !prototypes.isEmpty else { return nil }
        let resolvedHandicaps = handicaps ?? [Float](repeating: 0, count: prototypes.count)
        guard resolvedHandicaps.count == prototypes.count,
              resolvedHandicaps.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return nil
        }
        if prototypes.count == 1, resolvedHandicaps[0] == 0 {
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
                return resolvedHandicaps.withUnsafeBufferPointer { handicapBuf in
                    return curve.withUnsafeMutableBufferPointer { dst in
                        guard let curveBase = dst.baseAddress else { return ORE_ERR_INVALID }
                        return handle.use {
                            ore_speaker_scan_marks(
                                $0,
                                pcmBase,
                                Int32(samples.count),
                                protoBase,
                                handicapBuf.baseAddress,
                                Int32(nProtos),
                                Int32(ORE_SPEAKER_DEFAULT_CMVN),
                                Int32(ORE_SPEAKER_DEFAULT_WIN),
                                &wholeSim,
                                curveBase,
                                Int32(maxSteps),
                                &actualSteps,
                                nil
                            )
                        }
                    }
                }
            }
        }

        let count = min(Int(actualSteps), maxSteps)
        guard rc == ORE_OK, count > 0, wholeSim.isFinite else { return nil }
        let steps = Array(curve.prefix(count))
        guard steps.allSatisfy(\.isFinite) else { return nil }
        return VoiceLockSpeakerScan(wholeSimilarity: wholeSim, stepSimilarities: steps)
    }

    /// Runs a dense scan against all active marks and handicaps of `profile`.
    public func voiceScan(
        samples: [Float],
        profile: VoiceLockProfile,
        modelDirectory: URL
    ) -> VoiceLockSpeakerScan? {
        let protos = profile.effectivePrototypes
        guard !protos.isEmpty else { return nil }
        return voiceScan(
            samples: samples,
            againstPrototypes: protos.map(\.embedding),
            handicaps: protos.map(\.handicap),
            modelDirectory: modelDirectory
        )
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
              samples.count <= Int(Int32.max),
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
                        return handle.use {
                            ore_speaker_build_fddt(
                                $0,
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
    /// computes row-major `[T * 4]` 80 ms FDDT features with per-mark handicaps
    /// (`ore_speaker_build_fddt_marks`). Per 80 ms the mark with the largest
    /// handicapped `sim_short + sim_long` supplies both numbers; the mark
    /// nearer over the loud half of the take is returned as `bestPrototypeIndex`.
    /// One mark with zero handicap gives the legacy rows, bit by bit.
    public func buildFDDTWithBestMark(
        samples: [Float],
        againstPrototypes prototypes: [[Float]],
        handicaps: [Float]? = nil,
        includeRawLong: Bool = false,
        modelDirectory: URL
    ) -> (fddt: [Float], rawLong: [Float], bestPrototypeIndex: Int)? {
        guard !prototypes.isEmpty else { return nil }
        let resolvedHandicaps = handicaps ?? [Float](repeating: 0, count: prototypes.count)
        guard resolvedHandicaps.count == prototypes.count,
              resolvedHandicaps.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return nil
        }
        guard !samples.isEmpty,
              samples.count <= Int(Int32.max),
              let flat = Self.flattenPrototypes(prototypes),
              let handle = ensureHandle(modelDirectory: modelDirectory) else {
            return nil
        }

        let nProtos = flat.count / Self.embeddingDimension
        var maxSteps = max(16, samples.count / Int(ORE_SPEAKER_STEP_SAMPLES) + 8)
        var buffer = [Float](repeating: 0, count: maxSteps * Self.fddtDimension)
        var rawLongBuffer = includeRawLong ? [Float](repeating: 0, count: maxSteps * nProtos) : []
        var actualSteps: Int32 = 0
        var bestProto: Int32 = 0

        func runBuild(dst: inout [Float], rawDst: inout [Float], cap: Int) -> ore_status {
            samples.withUnsafeBufferPointer { pcm in
                guard let pcmBase = pcm.baseAddress else { return ORE_ERR_INVALID }
                return flat.withUnsafeBufferPointer { protoBuf in
                    guard let protoBase = protoBuf.baseAddress else { return ORE_ERR_INVALID }
                    return resolvedHandicaps.withUnsafeBufferPointer { handicapBuf in
                        return dst.withUnsafeMutableBufferPointer { out in
                            rawDst.withUnsafeMutableBufferPointer { rawOut in
                                guard let outBase = out.baseAddress else { return ORE_ERR_INVALID }
                                return handle.use {
                                    ore_speaker_build_fddt_marks_detail(
                                        $0,
                                        pcmBase,
                                        Int32(samples.count),
                                        protoBase,
                                        handicapBuf.baseAddress,
                                        Int32(nProtos),
                                        outBase,
                                        includeRawLong ? rawOut.baseAddress : nil,
                                        Int32(cap),
                                        &actualSteps,
                                        &bestProto,
                                        nil,
                                        nil
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        var rc = runBuild(dst: &buffer, rawDst: &rawLongBuffer, cap: maxSteps)
        if rc == ORE_OK, Int(actualSteps) > maxSteps {
            maxSteps = Int(actualSteps)
            buffer = [Float](repeating: 0, count: maxSteps * Self.fddtDimension)
            if includeRawLong {
                rawLongBuffer = [Float](repeating: 0, count: maxSteps * nProtos)
            }
            rc = runBuild(dst: &buffer, rawDst: &rawLongBuffer, cap: maxSteps)
        }
        guard rc == ORE_OK, actualSteps >= 0 else { return nil }
        let stepsCount = min(Int(actualSteps), maxSteps)
        let count = stepsCount * Self.fddtDimension
        let result = Array(buffer.prefix(count))
        guard result.allSatisfy(\.isFinite) else { return nil }
        let rawLong: [Float]
        if includeRawLong {
            let slice = Array(rawLongBuffer.prefix(stepsCount * nProtos))
            rawLong = slice.allSatisfy(\.isFinite) ? slice : []
        } else {
            rawLong = []
        }
        let chosen = (0..<nProtos).contains(Int(bestProto)) ? Int(bestProto) : 0
        return (fddt: result, rawLong: rawLong, bestPrototypeIndex: chosen)
    }

    /// Runs ONE variable-length ResNet34 pass (2.0 s sliding-window CMVN) and
    /// computes row-major `[T * 4]` 80 ms FDDT features across `1...maxPrototypes`
    /// normalized prototypes (optionally handicapped).
    public func buildFDDT(
        samples: [Float],
        againstPrototypes prototypes: [[Float]],
        handicaps: [Float]? = nil,
        modelDirectory: URL
    ) -> [Float]? {
        buildFDDTWithBestMark(
            samples: samples,
            againstPrototypes: prototypes,
            handicaps: handicaps,
            modelDirectory: modelDirectory
        )?.fddt
    }

    /// Builds `SpeakerConditioning` for a `VoiceLockProfile`: compares all active
    /// marks with their handicaps in one pass (`ore_speaker_build_fddt_marks`)
    /// and passes the mark nearer over the loud half of the take as the
    /// whole-take voice print. When a whispered mark is present, also captures
    /// per-step raw long-window spoken vs whispered likenesses for `WhisperMode`
    /// in the same pass. Where those say the owner does not whisper, the take is
    /// read against the other marks alone, so a whispered mark changes nothing
    /// in ordinary speech. A single zero-handicap mark stays bit-identical to
    /// the legacy path.
    /// - Parameter asWhisper: the small network heard a whisper in the take. Then it is read
    ///   against the whispered mark alone, unless it is plainly their ordinary voice.
    public func buildConditioning(
        samples: [Float],
        profile: VoiceLockProfile,
        modelDirectory: URL,
        asWhisper: Bool = false
    ) -> SpeakerConditioning? {
        let protos = profile.effectivePrototypes
        guard let whisperedIdx = protos.firstIndex(where: { $0.slot == .whispered }) else {
            return conditioning(samples: samples, protos: protos, profile: profile, modelDirectory: modelDirectory)?.made
        }
        guard let both = conditioning(
            samples: samples, protos: protos, profile: profile, modelDirectory: modelDirectory, includeRawLong: true
        ) else { return nil }
        let steps = WhisperMode.steps(
            fromFDDT: both.made.fddt,
            rawLongSimilarities: both.rawLong,
            prototypeCount: protos.count,
            spokenIndex: protos.firstIndex(where: { $0.slot == .anchorClean }) ?? 0,
            whisperedIndex: whisperedIdx
        )
        var made: SpeakerConditioning? = both.made
        let others = protos.filter { $0.slot != .whispered }
        let marks = others.isEmpty ? .all : WhisperMode.marks(steps: steps, networkHearsWhisper: asWhisper)
        switch marks {
        case .all: break
        case .spoken:
            made = conditioning(samples: samples, protos: others, profile: profile, modelDirectory: modelDirectory)?.made
        case .whispered:
            // The handicap only weighs it against the others.
            var alone = protos[whisperedIdx]
            alone.handicap = 0
            made = conditioning(samples: samples, protos: [alone], profile: profile, modelDirectory: modelDirectory)?.made
            // The door asks for the spoken one.
            made?.eyesDoor = both.made.eyesDoor
        }
        return made.flatMap {
            var whole = SpeakerConditioning(ownerEmbedding: $0.ownerEmbedding, fddt: $0.fddt, whisperSteps: steps)
            whole?.wholeVoice = $0.wholeVoice
            whole?.eyesDoor = $0.eyesDoor
            whole?.usedWhisperedMark = marks != .spoken
            whole?.spokenWholeSimilarity = $0.spokenWholeSimilarity
            return whole
        }
    }

    /// Builds `SpeakerConditioning` from the owner's spoken marks alone
    /// (excluding `.whispered`), matching an ordinary spoken take.
    public func buildSpokenConditioning(
        samples: [Float],
        profile: VoiceLockProfile,
        modelDirectory: URL
    ) -> SpeakerConditioning? {
        let others = profile.effectivePrototypes.filter { $0.slot != .whispered }
        guard !others.isEmpty else { return nil }
        return conditioning(
            samples: samples, protos: others, profile: profile, modelDirectory: modelDirectory
        )?.made
    }

    private func conditioning(
        samples: [Float],
        protos: [VoiceLockPrototype],
        profile: VoiceLockProfile,
        modelDirectory: URL,
        includeRawLong: Bool = false
    ) -> (made: SpeakerConditioning, rawLong: [Float])? {
        // The rows hold the likeness to the mark that won, and the door asks for the spoken one.
        let includeRawLong = includeRawLong || protos.count > 1 || protos.contains { $0.handicap != 0 }
        guard !protos.isEmpty, let built = buildFDDTWithBestMark(
            samples: samples,
            againstPrototypes: protos.map(\.embedding),
            handicaps: protos.map(\.handicap),
            includeRawLong: includeRawLong,
            modelDirectory: modelDirectory
        ) else {
            return nil
        }
        // Only a mark for another way of speaking replaces the whole-take voice
        // print; quiet and noisy marks of the same voice keep the spoken one.
        let chosen = protos[built.bestPrototypeIndex]
        let chosenEmbedding = [.whispered, .altStyle].contains(chosen.slot) ? chosen.embedding : profile.embedding
        guard let owner = SpeakerClustering.l2Normalize(chosenEmbedding),
              owner.count == Self.embeddingDimension,
              var made = SpeakerConditioning(ownerEmbedding: owner, fddt: built.fddt) else {
            return nil
        }
        if let handle = loadedHandle {
            var voices = ore_speaker_voices()
            handle.use { ore_speaker_last_voices($0, &voices) }
            let whole = withUnsafeBytes(of: voices.whole) { Array($0.bindMemory(to: Float.self)) }
            made.wholeVoice = whole.allSatisfy(\.isFinite) ? SpeakerClustering.l2Normalize(whole) ?? [] : []
        }
        let spokenProtos = profile.effectivePrototypes.filter { $0.slot != .whispered }.map(\.embedding)
        if !made.wholeVoice.isEmpty, !spokenProtos.isEmpty {
            made.spokenWholeSimilarity = Self.likeness(of: made.wholeVoice, to: spokenProtos)
        }
        let spoken = protos.firstIndex { $0.slot == .anchorClean } ?? 0
        made.eyesDoor = EyesDoor.score(
            rows: built.fddt,
            spoken: built.rawLong.isEmpty
                ? nil : stride(from: spoken, to: built.rawLong.count, by: protos.count).map { built.rawLong[$0] }
        )
        made.usedWhisperedMark = chosen.slot == .whispered
        return (made, built.rawLong)
    }

    /// For a recognizer that listens for the person in a sound whose voices nobody
    /// has looked at: it has that done together with its own work (`VoiceLook`).
    /// Not for a whispered take.
    /// - Parameter mark: which one of his the recognizer takes for the person.
    public func unseen(
        _ profile: VoiceLockProfile, mark: [Float], modelDirectory: URL
    ) -> SpeakerConditioning? {
        let spoken = profile.effectivePrototypes.filter { $0.slot != .whispered }
        guard let marks = Self.flattenPrototypes(spoken.map(\.embedding)),
              let handle = ensureHandle(modelDirectory: modelDirectory),
              var person = SpeakerConditioning(ownerEmbedding: mark) else { return nil }
        person.look = VoiceLook(handle, marks: marks, handicaps: spoken.map(\.handicap))
        return person
    }

    /// Looks at a sound that is still growing, so that the next question about
    /// it, or about its beginning, leaves only the last seconds to do. The
    /// answers are the same bit for bit. Stops when `goesOn` says no.
    public func workAhead(samples: [Float], modelDirectory: URL, while goesOn: @escaping @Sendable () -> Bool) {
        guard goesOn(), !samples.isEmpty, samples.count <= Int(ORE_SPEAKER_MAX_SAMPLES),
              let handle = ensureHandle(modelDirectory: modelDirectory) else { return }
        let watch = Watch(goesOn)
        withExtendedLifetime(watch) {
            _ = handle.use {
                ore_speaker_work_ahead(
                    $0, samples, Int32(samples.count),
                    { Unmanaged<Watch>.fromOpaque($0!).takeUnretainedValue().goesOn() ? 0 : 1 },
                    Unmanaged.passUnretained(watch).toOpaque()
                )
            }
        }
    }

    /// Forgets the sound of `workAhead` and what was found in it.
    public func forgetSoundAhead() {
        loadedHandle?.use { ore_speaker_forget($0) }
    }

    private final class Watch: Sendable {
        let goesOn: @Sendable () -> Bool
        init(_ goesOn: @escaping @Sendable () -> Bool) { self.goesOn = goesOn }
    }

    /// The nearest of `prototypes` to a voice, or nothing where one of them
    /// isn't a voice.
    static func likeness(of voice: [Float], to prototypes: [[Float]]) -> Float? {
        guard !prototypes.isEmpty, prototypes.count <= maxPrototypes else { return nil }
        var best: Float = -1
        for prototype in prototypes {
            guard prototype.count == voice.count, let owner = SpeakerClustering.l2Normalize(prototype) else {
                return nil
            }
            best = max(best, SpeakerClustering.cosineSimilarity(voice, owner))
        }
        return best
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

/// The voice engine, lent to a recognizer that has the voices in its sound looked at
/// within its own command to the graphics processor. Asked for them first, both
/// would wait for the processor twice. It doesn't keep the engine in memory.
final class VoiceLook: @unchecked Sendable, Equatable {
    private weak var handle: OreSpeakerEngine.Handle?
    /// The person's marks one behind the other, and what each has to be better by.
    let marks: [Float], handicaps: [Float]

    fileprivate init(_ handle: OreSpeakerEngine.Handle, marks: [Float], handicaps: [Float]) {
        (self.handle, self.marks, self.handicaps) = (handle, marks, handicaps)
    }

    func use(_ body: (_ speaker: OpaquePointer) -> ore_status) -> ore_status { handle?.use(body) ?? ORE_ERR_INVALID }

    static func == (one: VoiceLook, other: VoiceLook) -> Bool {
        one.handle === other.handle && one.marks == other.marks && one.handicaps == other.handicaps
    }
}

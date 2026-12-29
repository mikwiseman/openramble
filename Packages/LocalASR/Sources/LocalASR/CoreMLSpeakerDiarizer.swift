import CoreML
import DictationCore
import Foundation

/// Pure Apple CoreML on-device speaker diarization engine.
///
/// Runs `pyannote_segmentation.mlmodelc` (7-class powerset segmentation over 10s
/// sliding windows) followed by `wespeaker_v2.mlmodelc` (256-dim speaker
/// embeddings) entirely on CPU / Apple Neural Engine with zero network access
/// and zero external SDK dependencies.
public actor CoreMLSpeakerDiarizer {
    public enum Failure: Error, Sendable, Equatable, LocalizedError {
        case modelMissing(String)
        case invalidOutput(String)

        public var errorDescription: String? {
            switch self {
            case let .modelMissing(name): return "Speaker model component missing: \(name)"
            case let .invalidOutput(reason): return "Speaker diarization failed: \(reason)"
            }
        }
    }

    public static let sampleRate = 16_000
    public static let windowSamples = 160_000 // 10.0 s
    public static let hopSamples = 80_000     // 5.0 s
    public static let framesPerWindow = 589
    public static let localSpeakers = 3
    public static let embeddingDimension = 256
    /// Minimum audio duration (0.35 s) for a stable WeSpeaker embedding.
    public static let minimumVoiceEmbeddingSamples = 5_600

    private var segmentationModel: MLModel?
    private var embeddingModel: MLModel?
    private var segmentationLoadedDirectory: URL?
    private var embeddingLoadedDirectory: URL?
    private let oreSpeaker = OreSpeakerEngine()

    public init() {}

    public func prepare(modelDirectory: URL) throws {
        let needSeg = segmentationLoadedDirectory != modelDirectory || segmentationModel == nil
        let needEmb = embeddingLoadedDirectory != modelDirectory || embeddingModel == nil
        guard needSeg || needEmb else { return }

        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine

        if needSeg {
            let segURL = modelDirectory.appending(path: "pyannote_segmentation.mlmodelc", directoryHint: .isDirectory)
            guard FileManager.default.fileExists(atPath: segURL.path) else {
                throw Failure.modelMissing("pyannote_segmentation.mlmodelc")
            }
            segmentationModel = try MLModel(contentsOf: segURL, configuration: config)
            segmentationLoadedDirectory = modelDirectory
        }
        if needEmb {
            let embURL = modelDirectory.appending(path: "wespeaker_v2.mlmodelc", directoryHint: .isDirectory)
            guard FileManager.default.fileExists(atPath: embURL.path) else {
                throw Failure.modelMissing("wespeaker_v2.mlmodelc")
            }
            embeddingModel = try MLModel(contentsOf: embURL, configuration: config)
            embeddingLoadedDirectory = modelDirectory
        }
    }

    public func unload() async {
        segmentationModel = nil
        embeddingModel = nil
        segmentationLoadedDirectory = nil
        embeddingLoadedDirectory = nil
        await oreSpeaker.unload()
    }

    /// The speakers of a recording are told apart. Both Core ML models are for
    /// that alone and are opened again next time. Voice Lock listens with its
    /// own small engine, which stays; only without that engine's file does it
    /// need the second model, and then the model stays too.
    public func releaseRecordingModels() {
        segmentationModel = nil
        segmentationLoadedDirectory = nil
        guard let directory = embeddingLoadedDirectory,
              OreSpeakerEngine.weightFileURL(in: directory) != nil else { return }
        embeddingModel = nil
        embeddingLoadedDirectory = nil
    }

    /// Pre-loads the native C speaker engine (`weight.bin`) when present,
    /// falling back to `wespeaker_v2.mlmodelc`, so Voice Lock stays low-latency
    /// on the first take after launch.
    public func warmEmbeddingModel(modelDirectory: URL) async {
        if OreSpeakerEngine.weightFileURL(in: modelDirectory) != nil {
            await oreSpeaker.warm(modelDirectory: modelDirectory)
            return
        }
        _ = loadEmbeddingModelIfInstalled(modelDirectory: modelDirectory)
    }

    /// Extracts a single L2-normalized 256-dim WeSpeaker embedding from 16 kHz
    /// mono PCM without altering the input audio. Prefers the variable-length
    /// C engine (`ore_speaker.c`) over `weight.bin` (zero 10 s tiling, zero
    /// cross-clip bleed) and falls back cleanly to CoreML when only an
    /// `.mlmodelc` without `weight.bin` is present.
    public func voiceEmbedding(
        samples: [Float],
        modelDirectory: URL
    ) async -> [Float]? {
        guard samples.count >= Self.minimumVoiceEmbeddingSamples else {
            return nil
        }
        if let native = await oreSpeaker.voiceEmbedding(samples: samples, modelDirectory: modelDirectory) {
            return native
        }
        guard let model = loadEmbeddingModelIfInstalled(modelDirectory: modelDirectory) else {
            return nil
        }
        return computeWholeEmbedding(samples: samples, model: model)
    }

    /// The cleaner compares whole-take embeddings with the owner's voice
    /// samples. The dense Voice Lock scan weights frames by energy, which
    /// changes this comparison when the talkers have different levels.
    public func cleanerLikeness(
        samples: [Float],
        againstPrototypes prototypes: [[Float]],
        modelDirectory: URL
    ) async -> Float? {
        guard let voice = await oreSpeaker.voiceEmbedding(samples: samples, modelDirectory: modelDirectory) else {
            return nil
        }
        return OreSpeakerEngine.likeness(of: voice, to: prototypes)
    }

    /// Counts voiced, single-speaker, and mixed-speaker 80 ms steps in
    /// `samples` without any enrolled voiceprint (`ore_speaker_count_voices`).
    public func countVoices(
        samples: [Float],
        modelDirectory: URL
    ) async -> SpeakerVoiceCounts? {
        await oreSpeaker.countVoices(samples: samples, modelDirectory: modelDirectory)
    }

    /// Runs ONE variable-length `ore_speaker.c` pass with 2.0 s sliding-window
    /// CMVN and returns whole-clip similarity plus the dense 80 ms sliding-window
    /// owner similarity curve for per-word Viterbi filtering.
    public func voiceScan(
        samples: [Float],
        against voiceprint: [Float],
        modelDirectory: URL
    ) async -> VoiceLockSpeakerScan? {
        await oreSpeaker.voiceScan(
            samples: samples,
            against: voiceprint,
            modelDirectory: modelDirectory
        )
    }

    /// Runs ONE variable-length `ore_speaker.c` pass across all active marks
    /// (and handicaps) of `profile`.
    public func voiceScan(
        samples: [Float],
        profile: VoiceLockProfile,
        modelDirectory: URL
    ) async -> VoiceLockSpeakerScan? {
        await oreSpeaker.voiceScan(
            samples: samples,
            profile: profile,
            modelDirectory: modelDirectory
        )
    }

    /// Runs ONE variable-length `ore_speaker.c` pass and returns row-major
    /// `[T * 4]` 80 ms FDDT features for native `TS-FastConformer` conditioning.
    public func voiceFDDT(
        samples: [Float],
        against voiceprint: [Float],
        modelDirectory: URL
    ) async -> [Float]? {
        await oreSpeaker.buildFDDT(
            samples: samples,
            against: voiceprint,
            modelDirectory: modelDirectory
        )
    }

    /// Multi-prototype 80 ms FDDT features (`[T * 4]`) across `1...maxPrototypes`.
    public func voiceFDDT(
        samples: [Float],
        againstPrototypes prototypes: [[Float]],
        modelDirectory: URL
    ) async -> [Float]? {
        await oreSpeaker.buildFDDT(
            samples: samples,
            againstPrototypes: prototypes,
            modelDirectory: modelDirectory
        )
    }

    /// See `OreSpeakerEngine.unseen`.
    public func unseen(
        _ profile: VoiceLockProfile, mark: [Float], modelDirectory: URL
    ) async -> SpeakerConditioning? {
        await oreSpeaker.unseen(profile, mark: mark, modelDirectory: modelDirectory)
    }

    /// Builds `SpeakerConditioning` from a `VoiceLockProfile`: L2-normalized
    /// centroid for global FiLM + all `K` active prototypes for 80 ms FDDT.
    /// - Parameter asWhisper: the small network heard a whisper in it (`WhisperMode.marks`).
    public func speakerConditioning(
        samples: [Float],
        profile: VoiceLockProfile,
        modelDirectory: URL,
        asWhisper: Bool = false
    ) async -> SpeakerConditioning? {
        await oreSpeaker.buildConditioning(
            samples: samples,
            profile: profile,
            modelDirectory: modelDirectory,
            asWhisper: asWhisper
        )
    }

    /// Builds ordinary spoken-only `SpeakerConditioning` (excluding `.whispered`).
    public func spokenSpeakerConditioning(
        samples: [Float],
        profile: VoiceLockProfile,
        modelDirectory: URL
    ) async -> SpeakerConditioning? {
        await oreSpeaker.buildSpokenConditioning(
            samples: samples,
            profile: profile,
            modelDirectory: modelDirectory
        )
    }

    /// Looks at a sound that is still growing (`OreSpeakerEngine.workAhead`).
    public func workAhead(
        samples: [Float], modelDirectory: URL, while goesOn: @escaping @Sendable () -> Bool
    ) async {
        await oreSpeaker.workAhead(samples: samples, modelDirectory: modelDirectory, while: goesOn)
    }

    public func forgetSoundAhead() async {
        await oreSpeaker.forgetSoundAhead()
    }

    /// Returns the loaded `ore_speaker *` handle for `OreWhisperOwner`.
    func speakerHandle(modelDirectory: URL) async -> OreSpeakerEngine.Handle? {
        await oreSpeaker.speakerHandle(modelDirectory: modelDirectory)
    }

    /// Computes whole-clip and max sub-window cosine similarity against an
    /// enrolled 256-dim voiceprint. Prefers one single-pass variable-length
    /// `ore_speaker.c` scan and falls back to CoreML when `weight.bin` is absent.
    public func voiceSimilarity(
        samples: [Float],
        against voiceprint: [Float],
        modelDirectory: URL
    ) async -> (whole: Float, maxSubWindow: Float)? {
        guard samples.count >= Self.minimumVoiceEmbeddingSamples,
              voiceprint.count == Self.embeddingDimension,
              let target = SpeakerClustering.l2Normalize(voiceprint) else {
            return nil
        }
        if let scanned = await oreSpeaker.voiceScan(
            samples: samples,
            against: target,
            modelDirectory: modelDirectory
        ) {
            let maxSub = scanned.stepSimilarities.reduce(scanned.wholeSimilarity) { acc, v in
                v.isFinite ? max(acc, v) : acc
            }
            return (whole: scanned.wholeSimilarity, maxSubWindow: maxSub)
        }
        guard let model = loadEmbeddingModelIfInstalled(modelDirectory: modelDirectory) else {
            return nil
        }

        let subWindowSamples = 2 * Self.sampleRate
        let shortClipThreshold = Int(2.6 * Double(Self.sampleRate))

        // Fast path for clips <= 10.0 s (the vast majority of dictations):
        // tile once for exact CMVN and batch whole + sub-window masks in 1-2
        // CoreML passes (3 masked embeddings per pass).
        if samples.count <= Self.windowSamples {
            let activeSubRanges = activeSubWindowRanges(
                in: samples,
                windowSamples: subWindowSamples,
                shortClipThreshold: shortClipThreshold
            )
            let wholeRange = 0..<samples.count
            var ranges = [wholeRange]
            ranges.append(contentsOf: activeSubRanges)

            let embeddings = embedMaskedRanges(inTiledClip: samples[...], ranges: ranges, model: model)
            guard let wholeEmb = embeddings.first.flatMap({ $0 }) else { return nil }
            let wholeSim = SpeakerClustering.cosineSimilarity(wholeEmb, target)
            var maxSub = wholeSim
            for emb in embeddings.dropFirst() {
                if let emb {
                    maxSub = max(maxSub, SpeakerClustering.cosineSimilarity(emb, target))
                }
            }
            return (whole: wholeSim, maxSubWindow: maxSub)
        }

        // Longer takes (> 10.0 s): whole embedding from up to 3 evenly-spaced
        // 10 s chunks, plus up to 5 evenly-spaced active 2.0 s sub-windows.
        guard let wholeEmb = computeWholeEmbedding(samples: samples, model: model) else {
            return nil
        }
        let wholeSim = SpeakerClustering.cosineSimilarity(wholeEmb, target)
        let activeSubRanges = activeSubWindowRanges(
            in: samples,
            windowSamples: subWindowSamples,
            shortClipThreshold: shortClipThreshold
        )
        var maxSub = wholeSim
        for range in activeSubRanges {
            let subSlice = samples[range]
            if let subEmb = embedMaskedRanges(
                inTiledClip: subSlice,
                ranges: [0..<subSlice.count],
                model: model
            ).first.flatMap({ $0 }) {
                maxSub = max(maxSub, SpeakerClustering.cosineSimilarity(subEmb, target))
            }
        }
        return (whole: wholeSim, maxSubWindow: maxSub)
    }

    /// Computes whole-clip and max sub-window handicapped similarity across all
    /// active marks of `profile`. A single zero-handicap mark delegates
    /// bit-identically to `voiceSimilarity(samples:against:modelDirectory:)`.
    public func voiceSimilarity(
        samples: [Float],
        profile: VoiceLockProfile,
        modelDirectory: URL
    ) async -> (whole: Float, maxSubWindow: Float)? {
        let protos = profile.effectivePrototypes
        guard !protos.isEmpty else { return nil }
        if protos.count == 1, protos[0].handicap == 0 {
            return await voiceSimilarity(samples: samples, against: protos[0].embedding, modelDirectory: modelDirectory)
        }
        guard samples.count >= Self.minimumVoiceEmbeddingSamples else { return nil }
        if let scanned = await oreSpeaker.voiceScan(
            samples: samples,
            profile: profile,
            modelDirectory: modelDirectory
        ) {
            let maxSub = scanned.stepSimilarities.reduce(scanned.wholeSimilarity) { acc, v in
                v.isFinite ? max(acc, v) : acc
            }
            return (whole: scanned.wholeSimilarity, maxSubWindow: maxSub)
        }
        guard let model = loadEmbeddingModelIfInstalled(modelDirectory: modelDirectory) else {
            return nil
        }

        let subWindowSamples = 2 * Self.sampleRate
        let shortClipThreshold = Int(2.6 * Double(Self.sampleRate))

        if samples.count <= Self.windowSamples {
            let activeSubRanges = activeSubWindowRanges(
                in: samples,
                windowSamples: subWindowSamples,
                shortClipThreshold: shortClipThreshold
            )
            var ranges = [0..<samples.count]
            ranges.append(contentsOf: activeSubRanges)
            let embeddings = embedMaskedRanges(inTiledClip: samples[...], ranges: ranges, model: model)
            guard let wholeEmb = embeddings.first.flatMap({ $0 }),
                  let wholeBest = VoiceLockGate.bestSimilarity(embedding: wholeEmb, against: protos) else {
                return nil
            }
            var maxSub = wholeBest.similarity
            for emb in embeddings.dropFirst() {
                if let emb, let best = VoiceLockGate.bestSimilarity(embedding: emb, against: protos) {
                    maxSub = max(maxSub, best.similarity)
                }
            }
            return (whole: wholeBest.similarity, maxSubWindow: maxSub)
        }

        guard let wholeEmb = computeWholeEmbedding(samples: samples, model: model),
              let wholeBest = VoiceLockGate.bestSimilarity(embedding: wholeEmb, against: protos) else {
            return nil
        }
        let activeSubRanges = activeSubWindowRanges(
            in: samples,
            windowSamples: subWindowSamples,
            shortClipThreshold: shortClipThreshold
        )
        var maxSub = wholeBest.similarity
        for range in activeSubRanges {
            let subSlice = samples[range]
            if let subEmb = embedMaskedRanges(
                inTiledClip: subSlice,
                ranges: [0..<subSlice.count],
                model: model
            ).first.flatMap({ $0 }),
               let best = VoiceLockGate.bestSimilarity(embedding: subEmb, against: protos) {
                maxSub = max(maxSub, best.similarity)
            }
        }
        return (whole: wholeBest.similarity, maxSubWindow: maxSub)
    }

    private func loadEmbeddingModelIfInstalled(modelDirectory: URL) -> MLModel? {
        if embeddingLoadedDirectory == modelDirectory, let embeddingModel {
            return embeddingModel
        }
        let embURL = modelDirectory.appending(path: "wespeaker_v2.mlmodelc", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: embURL.path) else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        guard let loaded = try? MLModel(contentsOf: embURL, configuration: config) else {
            return nil
        }
        embeddingModel = loaded
        embeddingLoadedDirectory = modelDirectory
        return loaded
    }

    private func computeWholeEmbedding(samples: [Float], model: MLModel) -> [Float]? {
        if samples.count <= Self.windowSamples {
            return embedMaskedRanges(
                inTiledClip: samples[...],
                ranges: [0..<samples.count],
                model: model
            ).first.flatMap { $0 }
        }

        // Up to 3 evenly-spaced 10 s chunks across a long clip.
        let maxStart = samples.count - Self.windowSamples
        let chunkCount = min(3, max(2, Int(ceil(Double(samples.count) / Double(Self.windowSamples)))))
        var sum = [Float](repeating: 0, count: Self.embeddingDimension)
        var validChunks = 0
        for i in 0..<chunkCount {
            let start = chunkCount == 1
                ? 0
                : Int((Double(i) * Double(maxStart) / Double(chunkCount - 1)).rounded(.down))
            let slice = samples[start..<(start + Self.windowSamples)]
            if let emb = embedMaskedRanges(
                inTiledClip: slice,
                ranges: [0..<slice.count],
                model: model
            ).first.flatMap({ $0 }) {
                for d in 0..<Self.embeddingDimension { sum[d] += emb[d] }
                validChunks += 1
            }
        }
        guard validChunks > 0 else { return nil }
        return SpeakerClustering.l2Normalize(sum)
    }

    private func activeSubWindowRanges(
        in samples: [Float],
        windowSamples: Int,
        shortClipThreshold: Int
    ) -> [Range<Int>] {
        guard samples.count > shortClipThreshold, samples.count >= windowSamples else {
            return []
        }
        let maxStart = samples.count - windowSamples
        let windowCount = min(5, max(2, Int(Double(samples.count) / (1.8 * Double(Self.sampleRate)))))
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(windowCount)
        for i in 0..<windowCount {
            let start = windowCount == 1
                ? 0
                : Int((Double(i) * Double(maxStart) / Double(windowCount - 1)).rounded(.down))
            let end = min(samples.count, start + windowSamples)
            if Self.rms(samples[start..<end]) >= 0.002 {
                ranges.append(start..<end)
            }
        }
        return ranges
    }

    /// Runs `wespeaker_v2.mlmodelc` over a single clip (`<= 10.0 s`) tiled to
    /// 160,000 samples (preserving exact clip CMVN without silence-pad drift),
    /// batching up to 3 masked pooling ranges per CoreML prediction.
    private func embedMaskedRanges(
        inTiledClip clip: ArraySlice<Float>,
        ranges: [Range<Int>],
        model: MLModel
    ) -> [[Float]?] {
        guard !clip.isEmpty, !ranges.isEmpty else { return [] }
        guard let waveformArray = try? MLMultiArray(
            shape: [NSNumber(value: Self.localSpeakers), NSNumber(value: Self.windowSamples)],
            dataType: .float32
        ),
        let maskArray = try? MLMultiArray(
            shape: [NSNumber(value: Self.localSpeakers), NSNumber(value: Self.framesPerWindow)],
            dataType: .float32
        ) else {
            return Array(repeating: nil, count: ranges.count)
        }

        // Fill waveform row 0 by tiling `clip` across all 160,000 samples;
        // zero rows 1..2 (wespeaker_v2 extracts fbank/ResNet features from row 0
        // and applies all 3 mask rows during statistics pooling).
        let wavePtr = waveformArray.dataPointer.assumingMemoryBound(to: Float.self)
        let clipCount = min(clip.count, Self.windowSamples)
        clip.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            var written = 0
            while written < Self.windowSamples {
                let copyCount = min(clipCount, Self.windowSamples - written)
                wavePtr.advanced(by: written).update(from: base, count: copyCount)
                written += copyCount
            }
        }
        for s in 1..<Self.localSpeakers {
            wavePtr.advanced(by: s * Self.windowSamples).initialize(repeating: 0, count: Self.windowSamples)
        }

        let maskPtr = maskArray.dataPointer.assumingMemoryBound(to: Float.self)
        var results = [[Float]?](repeating: nil, count: ranges.count)

        var batchStart = 0
        while batchStart < ranges.count {
            let batchEnd = min(ranges.count, batchStart + Self.localSpeakers)
            let batchSize = batchEnd - batchStart

            for slot in 0..<Self.localSpeakers {
                let row = maskPtr.advanced(by: slot * Self.framesPerWindow)
                row.initialize(repeating: 0, count: Self.framesPerWindow)
                if slot < batchSize {
                    let range = ranges[batchStart + slot]
                    let startFrame = max(0, min(
                        Self.framesPerWindow - 1,
                        Int((Double(range.lowerBound) / Double(Self.windowSamples) * Double(Self.framesPerWindow)).rounded(.down))
                    ))
                    let endFrame = max(startFrame + 1, min(
                        Self.framesPerWindow,
                        Int((Double(range.upperBound) / Double(Self.windowSamples) * Double(Self.framesPerWindow)).rounded(.up))
                    ))
                    for t in startFrame..<endFrame {
                        row[t] = 1.0
                    }
                }
            }

            guard let input = try? MLDictionaryFeatureProvider(dictionary: [
                "waveform": MLFeatureValue(multiArray: waveformArray),
                "mask": MLFeatureValue(multiArray: maskArray),
            ]),
            let output = try? model.prediction(from: input),
            let embArray = output.featureValue(for: "embedding")?.multiArrayValue else {
                batchStart = batchEnd
                continue
            }

            let embPtr = embArray.dataPointer.assumingMemoryBound(to: Float.self)
            for slot in 0..<batchSize {
                var vec = [Float](repeating: 0, count: Self.embeddingDimension)
                let row = embPtr.advanced(by: slot * Self.embeddingDimension)
                for d in 0..<Self.embeddingDimension { vec[d] = row[d] }
                results[batchStart + slot] = SpeakerClustering.l2Normalize(vec)
            }

            batchStart = batchEnd
        }

        return results
    }

    /// One 10 s analysis window of a recording.
    struct AnalysisWindow: Equatable, Sendable {
        /// First sample the segmentation model reads. Turns are reported
        /// from here.
        var start: Int
        /// Real samples from `start`. Fewer than `windowSamples` in the last
        /// window when the recording does not divide evenly; the segmentation
        /// model hears silence after them, which keeps the end of speech
        /// where it is.
        var length: Int
        /// First of the 10 s the voice embedding model reads: `start`, or
        /// earlier when that keeps the window inside the recording. Real
        /// speech in place of silence keeps the last window's voice like the
        /// rest of the recording.
        var embeddingStart: Int
    }

    /// Cuts a recording into 10 s windows every 5 s, the last one holding the
    /// remainder. The embedding model never hears the silence that fills the
    /// rest of that window: seconds of zeros shifted its voice embedding far
    /// enough to read as a second person at the very end of one-person
    /// clips. It reads the recording's last 10 s instead. A recording shorter
    /// than one window has no other audio, so its window keeps the silence.
    static func analysisWindows(totalSamples: Int) -> [AnalysisWindow] {
        guard totalSamples > 0 else { return [] }
        let lastEmbeddingStart = max(0, totalSamples - windowSamples)
        var windows: [AnalysisWindow] = []
        var start = 0
        while start < totalSamples {
            windows.append(AnalysisWindow(
                start: start,
                length: min(windowSamples, totalSamples - start),
                embeddingStart: min(start, lastEmbeddingStart)
            ))
            if start + windowSamples >= totalSamples { break }
            start += hopSamples
        }
        return windows
    }

    /// The segmentation frame heard at the centre of embedding frame
    /// `embeddingFrame`, or nil where that frame lies outside the window's
    /// real audio.
    static func segmentationFrame(forEmbeddingFrame embeddingFrame: Int, in window: AnalysisWindow) -> Int? {
        let samplesPerFrame = Double(windowSamples) / Double(framesPerWindow)
        let shift = Double(window.start - window.embeddingStart) / samplesPerFrame
        let frame = Int((Double(embeddingFrame) + 0.5 - shift).rounded(.down))
        let realFrames = min(
            framesPerWindow,
            Int(ceil(Double(window.length) / Double(windowSamples) * Double(framesPerWindow)))
        )
        return (0..<realFrames).contains(frame) ? frame : nil
    }

    private static func rms(_ slice: ArraySlice<Float>) -> Float {
        guard !slice.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in slice { sumSq += s * s }
        return sqrt(sumSq / Float(slice.count))
    }

    /// Diarizes a local audio/video file by decoding 16 kHz mono PCM and running
    /// the on-device CoreML segmentation + embedding pipeline.
    public func diarize(
        fileURL: URL,
        modelDirectory: URL,
        distanceThreshold: Float = SpeakerClustering.defaultDistanceThreshold,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> DiarizationResult {
        try prepare(modelDirectory: modelDirectory)
        let samples = try AudioFileReader().samples(from: fileURL)
        return try diarize(
            samples: samples,
            modelDirectory: modelDirectory,
            distanceThreshold: distanceThreshold,
            onProgress: onProgress
        )
    }

    /// Diarizes 16 kHz mono Float32 PCM samples (`[-1, 1]`).
    public func diarize(
        samples: [Float],
        modelDirectory: URL,
        distanceThreshold: Float = SpeakerClustering.defaultDistanceThreshold,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws -> DiarizationResult {
        try prepare(modelDirectory: modelDirectory)
        guard let segModel = segmentationModel, let embModel = embeddingModel else {
            throw Failure.modelMissing("CoreML speaker models")
        }
        guard !samples.isEmpty else { return DiarizationResult() }

        let totalSamples = samples.count
        let windows = Self.analysisWindows(totalSamples: totalSamples)

        let frameDuration = Double(Self.windowSamples) / Double(Self.sampleRate) / Double(Self.framesPerWindow)
        let minActiveFrames = 18 // ~0.30 s minimum clean turn inside a 10s window
        var turns: [DiarizationTurnInput] = []

        let audioArray = try MLMultiArray(shape: [1, 1, NSNumber(value: Self.windowSamples)], dataType: .float32)
        let waveformArray = try MLMultiArray(shape: [NSNumber(value: Self.localSpeakers), NSNumber(value: Self.windowSamples)], dataType: .float32)
        let maskArray = try MLMultiArray(shape: [NSNumber(value: Self.localSpeakers), NSNumber(value: Self.framesPerWindow)], dataType: .float32)

        for (windowIndex, window) in windows.enumerated() {
            try Task.checkCancellation()
            let startSample = window.start
            let validCount = window.length
            let validFrames = min(
                Self.framesPerWindow,
                Int(ceil(Double(validCount) / Double(Self.windowSamples) * Double(Self.framesPerWindow)))
            )
            let embeddingCount = min(Self.windowSamples, totalSamples - window.embeddingStart)

            // Fill segmentation audio [1, 1, 160000] from the window and the
            // repeated waveform [3, 160000] from the embedding's 10 s.
            let audioPtr = audioArray.dataPointer.assumingMemoryBound(to: Float.self)
            let wavePtr = waveformArray.dataPointer.assumingMemoryBound(to: Float.self)
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                audioPtr.update(from: base.advanced(by: startSample), count: validCount)
                if validCount < Self.windowSamples {
                    audioPtr.advanced(by: validCount).initialize(repeating: 0, count: Self.windowSamples - validCount)
                }
                let embeddingSlice = base.advanced(by: window.embeddingStart)
                for s in 0..<Self.localSpeakers {
                    let row = wavePtr.advanced(by: s * Self.windowSamples)
                    row.update(from: embeddingSlice, count: embeddingCount)
                    if embeddingCount < Self.windowSamples {
                        row.advanced(by: embeddingCount).initialize(repeating: 0, count: Self.windowSamples - embeddingCount)
                    }
                }
            }

            let segInput = try MLDictionaryFeatureProvider(dictionary: ["audio": MLFeatureValue(multiArray: audioArray)])
            let segOut = try segModel.prediction(from: segInput)
            guard let segmentsArray = segOut.featureValue(for: "segments")?.multiArrayValue else {
                throw Failure.invalidOutput("missing segmentation logits")
            }

            // Decode 7-class powerset argmax per frame:
            // 0: silence, 1: spk0, 2: spk1, 3: spk2, 4: 0+1, 5: 0+2, 6: 1+2.
            var anyActive = [[Bool]](repeating: [Bool](repeating: false, count: Self.framesPerWindow), count: Self.localSpeakers)
            var soloActive = [[Bool]](repeating: [Bool](repeating: false, count: Self.framesPerWindow), count: Self.localSpeakers)
            var activeCounts = [0, 0, 0]
            var soloCounts = [0, 0, 0]

            let segPtr = segmentsArray.dataPointer.assumingMemoryBound(to: Float.self)
            for t in 0..<validFrames {
                let rowOffset = t * 7
                var bestClass = 0
                var bestScore = segPtr[rowOffset]
                for c in 1..<7 {
                    let score = segPtr[rowOffset + c]
                    if score > bestScore {
                        bestScore = score
                        bestClass = c
                    }
                }
                switch bestClass {
                case 1:
                    anyActive[0][t] = true; soloActive[0][t] = true
                    activeCounts[0] += 1; soloCounts[0] += 1
                case 2:
                    anyActive[1][t] = true; soloActive[1][t] = true
                    activeCounts[1] += 1; soloCounts[1] += 1
                case 3:
                    anyActive[2][t] = true; soloActive[2][t] = true
                    activeCounts[2] += 1; soloCounts[2] += 1
                case 4:
                    anyActive[0][t] = true; anyActive[1][t] = true
                    activeCounts[0] += 1; activeCounts[1] += 1
                case 5:
                    anyActive[0][t] = true; anyActive[2][t] = true
                    activeCounts[0] += 1; activeCounts[2] += 1
                case 6:
                    anyActive[1][t] = true; anyActive[2][t] = true
                    activeCounts[1] += 1; activeCounts[2] += 1
                default:
                    break
                }
            }

            // Mask frames follow the embedding's 10 s, which start earlier
            // than the segmentation window in the last one.
            let maskSource = (0..<Self.framesPerWindow).map {
                Self.segmentationFrame(forEmbeddingFrame: $0, in: window)
            }
            let maskPtr = maskArray.dataPointer.assumingMemoryBound(to: Float.self)
            var hasAnySpeaker = false
            for s in 0..<Self.localSpeakers {
                let useSolo = soloCounts[s] >= minActiveFrames
                if activeCounts[s] >= minActiveFrames { hasAnySpeaker = true }
                let row = maskPtr.advanced(by: s * Self.framesPerWindow)
                let source = useSolo ? soloActive[s] : anyActive[s]
                for t in 0..<Self.framesPerWindow {
                    row[t] = maskSource[t].map { source[$0] ? 1.0 : 0.0 } ?? 0.0
                }
            }

            if hasAnySpeaker {
                let embInput = try MLDictionaryFeatureProvider(dictionary: [
                    "waveform": MLFeatureValue(multiArray: waveformArray),
                    "mask": MLFeatureValue(multiArray: maskArray),
                ])
                let embOut = try embModel.prediction(from: embInput)
                guard let embArray = embOut.featureValue(for: "embedding")?.multiArrayValue else {
                    throw Failure.invalidOutput("missing speaker embeddings")
                }

                let embPtr = embArray.dataPointer.assumingMemoryBound(to: Float.self)
                let windowStartSec = Double(startSample) / Double(Self.sampleRate)
                let maxSec = Double(totalSamples) / Double(Self.sampleRate)

                for s in 0..<Self.localSpeakers where activeCounts[s] >= minActiveFrames {
                    var vec = [Float](repeating: 0, count: Self.embeddingDimension)
                    let row = embPtr.advanced(by: s * Self.embeddingDimension)
                    for d in 0..<Self.embeddingDimension { vec[d] = row[d] }
                    guard let normalized = SpeakerClustering.l2Normalize(vec) else { continue }

                    // Extract contiguous active spans for this local speaker.
                    var spanStart: Int?
                    for t in 0...validFrames {
                        let on = t < validFrames && anyActive[s][t]
                        if on, spanStart == nil {
                            spanStart = t
                        } else if !on, let startFrame = spanStart {
                            let length = t - startFrame
                            if length >= 10 {
                                let startSec = windowStartSec + Double(startFrame) * frameDuration
                                let endSec = min(maxSec, windowStartSec + Double(t) * frameDuration)
                                if endSec > startSec {
                                    turns.append(DiarizationTurnInput(
                                        start: startSec,
                                        end: endSec,
                                        embedding: normalized
                                    ))
                                }
                            }
                            spanStart = nil
                        }
                    }
                }
            }

            onProgress?(Double(windowIndex + 1) / Double(windows.count))
        }

        return SpeakerClustering.cluster(turns: turns, distanceThreshold: distanceThreshold)
    }
}

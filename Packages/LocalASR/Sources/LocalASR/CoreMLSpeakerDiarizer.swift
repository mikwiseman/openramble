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

    private var segmentationModel: MLModel?
    private var embeddingModel: MLModel?
    private var loadedDirectory: URL?

    public init() {}

    public func prepare(modelDirectory: URL) throws {
        if loadedDirectory == modelDirectory, segmentationModel != nil, embeddingModel != nil {
            return
        }
        let segURL = modelDirectory.appending(path: "pyannote_segmentation.mlmodelc", directoryHint: .isDirectory)
        let embURL = modelDirectory.appending(path: "wespeaker_v2.mlmodelc", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: segURL.path) else {
            throw Failure.modelMissing("pyannote_segmentation.mlmodelc")
        }
        guard FileManager.default.fileExists(atPath: embURL.path) else {
            throw Failure.modelMissing("wespeaker_v2.mlmodelc")
        }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        segmentationModel = try MLModel(contentsOf: segURL, configuration: config)
        embeddingModel = try MLModel(contentsOf: embURL, configuration: config)
        loadedDirectory = modelDirectory
    }

    public func unload() {
        segmentationModel = nil
        embeddingModel = nil
        loadedDirectory = nil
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
        var windowStarts: [Int] = []
        var offset = 0
        while offset < totalSamples {
            windowStarts.append(offset)
            if offset + Self.windowSamples >= totalSamples { break }
            offset += Self.hopSamples
        }

        let frameDuration = Double(Self.windowSamples) / Double(Self.sampleRate) / Double(Self.framesPerWindow)
        let minActiveFrames = 18 // ~0.30 s minimum clean turn inside a 10s window
        var turns: [DiarizationTurnInput] = []

        let audioArray = try MLMultiArray(shape: [1, 1, NSNumber(value: Self.windowSamples)], dataType: .float32)
        let waveformArray = try MLMultiArray(shape: [NSNumber(value: Self.localSpeakers), NSNumber(value: Self.windowSamples)], dataType: .float32)
        let maskArray = try MLMultiArray(shape: [NSNumber(value: Self.localSpeakers), NSNumber(value: Self.framesPerWindow)], dataType: .float32)

        for (windowIndex, startSample) in windowStarts.enumerated() {
            try Task.checkCancellation()
            let validCount = min(Self.windowSamples, totalSamples - startSample)
            let validFrames = min(
                Self.framesPerWindow,
                Int(ceil(Double(validCount) / Double(Self.windowSamples) * Double(Self.framesPerWindow)))
            )

            // Fill segmentation audio [1, 1, 160000] and repeated waveform [3, 160000].
            let audioPtr = audioArray.dataPointer.assumingMemoryBound(to: Float.self)
            let wavePtr = waveformArray.dataPointer.assumingMemoryBound(to: Float.self)
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                let slice = base.advanced(by: startSample)
                audioPtr.update(from: slice, count: validCount)
                if validCount < Self.windowSamples {
                    audioPtr.advanced(by: validCount).initialize(repeating: 0, count: Self.windowSamples - validCount)
                }
                for s in 0..<Self.localSpeakers {
                    let row = wavePtr.advanced(by: s * Self.windowSamples)
                    row.update(from: slice, count: validCount)
                    if validCount < Self.windowSamples {
                        row.advanced(by: validCount).initialize(repeating: 0, count: Self.windowSamples - validCount)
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

            let maskPtr = maskArray.dataPointer.assumingMemoryBound(to: Float.self)
            var hasAnySpeaker = false
            for s in 0..<Self.localSpeakers {
                let useSolo = soloCounts[s] >= minActiveFrames
                if activeCounts[s] >= minActiveFrames { hasAnySpeaker = true }
                let row = maskPtr.advanced(by: s * Self.framesPerWindow)
                let source = useSolo ? soloActive[s] : anyActive[s]
                for t in 0..<Self.framesPerWindow {
                    row[t] = source[t] ? 1.0 : 0.0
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

            onProgress?(Double(windowIndex + 1) / Double(windowStarts.count))
        }

        return SpeakerClustering.cluster(turns: turns, distanceThreshold: distanceThreshold)
    }
}

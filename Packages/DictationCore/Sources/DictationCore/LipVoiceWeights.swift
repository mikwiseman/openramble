import Foundation

/// Trained parameters for the linear lips-and-voice matcher (8,400 numbers:
/// `V`, `A`, `B`) and the two logistic 80 ms evidence heads (`voice`, `both`),
/// written by `scripts/generate_lips_voice_fixtures.py` (`LVW1` little-endian
/// binary format). They are taught on the face points of Apple's Vision.
///
/// Weights were trained on the AMI Meeting Corpus (CC BY 4.0); see
/// `Resources/LIPS-VOICE-ATTRIBUTION.md`.
public struct LipVoiceWeights: Sendable, Equatable {
    public static let mouthWidth = 18
    public static let mouthHeight = 14
    public static let mouthPixelCount = mouthWidth * mouthHeight
    public static let lipGeometryCount = 2
    public static let lipPCAComponents = 24
    public static let lipContextRadius = 4
    public static let lipContextDimension = (lipGeometryCount + lipPCAComponents) * (2 * lipContextRadius + 1)
    public static let melBandCount = 20
    public static let earContextRadius = 1
    public static let earContextDimension = melBandCount * (2 * earContextRadius + 1)
    public static let embeddingDimension = 8
    public static let voiceFeatureDimension = 15
    public static let bothFeatureDimension = 50

    /// Standardized logistic regression head (`((x - mean) / std) · coefficients + intercept`).
    public struct LogisticHead: Sendable, Equatable {
        public let mean: [Double]
        public let std: [Double]
        public let coefficients: [Double]
        public let intercept: Double

        public init?(mean: [Double], std: [Double], coefficients: [Double], intercept: Double) {
            guard !mean.isEmpty,
                  mean.count == std.count,
                  mean.count == coefficients.count,
                  intercept.isFinite,
                  mean.allSatisfy(\.isFinite),
                  std.allSatisfy({ $0.isFinite && $0 > 0 }),
                  coefficients.allSatisfy(\.isFinite) else {
                return nil
            }
            self.mean = mean
            self.std = std
            self.coefficients = coefficients
            self.intercept = intercept
        }

        public func score(_ features: [Double]) -> Double {
            guard features.count == coefficients.count else { return 0 }
            var total = intercept
            for index in 0..<coefficients.count {
                total += ((features[index] - mean[index]) / std[index]) * coefficients[index]
            }
            return total
        }
    }

    /// Row-major `[24 x 252]` PCA projection for normalized 18x14 mouth pixels (`V`).
    public let mouthPCA: [Float]
    /// Row-major `[234 x 8]` canonical projection for `±4` frame lip context (`A`).
    public let lipProjection: [Double]
    /// Row-major `[60 x 8]` canonical projection for `±1` frame audio mel context (`B`).
    public let earProjection: [Double]
    /// 15-feature voice-only 80 ms log-odds head (`voice`).
    public let voiceHead: LogisticHead
    /// 50-feature voice+lips 80 ms log-odds head (`both`).
    public let bothHead: LogisticHead

    /// Bundled weights loaded once from `DictationCore` resources via `LocalFile.read`.
    public static let bundled: LipVoiceWeights? = loadBundled()

    public static func loadBundled() -> LipVoiceWeights? {
        guard let url = Bundle.module.url(forResource: "lips-voice-final", withExtension: "bin"),
              let data = try? LocalFile.read(url) else {
            return nil
        }
        return LipVoiceWeights(data: data)
    }

    public init?(data: Data) {
        let headerBytes = 32
        let vCount = Self.lipPCAComponents * Self.mouthPixelCount
        let aCount = Self.lipContextDimension * Self.embeddingDimension
        let bCount = Self.earContextDimension * Self.embeddingDimension
        let voiceDoubles = Self.voiceFeatureDimension * 3 + 1
        let bothDoubles = Self.bothFeatureDimension * 3 + 1
        let expectedBytes = headerBytes
            + vCount * MemoryLayout<UInt32>.size
            + (aCount + bCount + voiceDoubles + bothDoubles) * MemoryLayout<UInt64>.size

        guard data.count == expectedBytes else { return nil }
        let bytes = [UInt8](data)
        guard bytes[0] == 0x4C, bytes[1] == 0x56, bytes[2] == 0x57, bytes[3] == 0x31 else {
            // "LVW1"
            return nil
        }

        var offset = 4
        func readUInt32() -> UInt32 {
            let value = UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
            offset += 4
            return value
        }
        func readFloat32Array(count: Int) -> [Float] {
            var out: [Float] = []
            out.reserveCapacity(count)
            for _ in 0..<count {
                out.append(Float(bitPattern: readUInt32()))
            }
            return out
        }
        func readFloat64() -> Double {
            let lo = UInt64(readUInt32())
            let hi = UInt64(readUInt32())
            return Double(bitPattern: lo | (hi << 32))
        }
        func readFloat64Array(count: Int) -> [Double] {
            var out: [Double] = []
            out.reserveCapacity(count)
            for _ in 0..<count {
                out.append(readFloat64())
            }
            return out
        }

        guard Int(readUInt32()) == Self.mouthPixelCount,
              Int(readUInt32()) == Self.lipPCAComponents,
              Int(readUInt32()) == Self.lipContextDimension,
              Int(readUInt32()) == Self.earContextDimension,
              Int(readUInt32()) == Self.embeddingDimension,
              Int(readUInt32()) == Self.voiceFeatureDimension,
              Int(readUInt32()) == Self.bothFeatureDimension else {
            return nil
        }

        let mouthPCA = readFloat32Array(count: vCount)
        let lipProjection = readFloat64Array(count: aCount)
        let earProjection = readFloat64Array(count: bCount)

        let voiceMean = readFloat64Array(count: Self.voiceFeatureDimension)
        let voiceStd = readFloat64Array(count: Self.voiceFeatureDimension)
        let voiceCoef = readFloat64Array(count: Self.voiceFeatureDimension)
        let voiceIntercept = readFloat64()

        let bothMean = readFloat64Array(count: Self.bothFeatureDimension)
        let bothStd = readFloat64Array(count: Self.bothFeatureDimension)
        let bothCoef = readFloat64Array(count: Self.bothFeatureDimension)
        let bothIntercept = readFloat64()

        guard offset == expectedBytes,
              mouthPCA.allSatisfy(\.isFinite),
              lipProjection.allSatisfy(\.isFinite),
              earProjection.allSatisfy(\.isFinite),
              let voiceHead = LogisticHead(
                  mean: voiceMean,
                  std: voiceStd,
                  coefficients: voiceCoef,
                  intercept: voiceIntercept
              ),
              let bothHead = LogisticHead(
                  mean: bothMean,
                  std: bothStd,
                  coefficients: bothCoef,
                  intercept: bothIntercept
              ) else {
            return nil
        }

        self.mouthPCA = mouthPCA
        self.lipProjection = lipProjection
        self.earProjection = earProjection
        self.voiceHead = voiceHead
        self.bothHead = bothHead
    }
}

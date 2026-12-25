import Foundation

/// One 25 fps video frame's mouth geometry and 18x14 greyscale mouth crop.
///
/// Matches the `small()` representation in `own.py`: `opening` is inner lip
/// opening divided by face height, `width` is mouth width divided by face
/// width, and `mouthPixels` holds `18 * 14 = 252` greyscale bytes (0...255).
public struct LipPicture: Sendable, Equatable {
    public let seen: Bool
    public let opening: Float
    public let width: Float
    public let mouthPixels: [UInt8]

    public static let unseen = LipPicture(seen: false, opening: .nan, width: .nan, mouthPixels: [])

    public init(seen: Bool, opening: Float, width: Float, mouthPixels: [UInt8]) {
        self.seen = seen
        self.opening = opening
        self.width = width
        self.mouthPixels = mouthPixels
    }

    /// Fills unseen frames that lack finite geometry or a 252-byte mouth crop:
    /// linearly interpolates `opening` and `width` across `seen` frames
    /// (edge-clamped, matching `np.interp`), and fills empty `mouthPixels` from
    /// the nearest `seen` frame (left tie-break). Returns `nil` when fewer than
    /// 3 valid `seen` frames exist.
    public static func interpolatingUnseen(_ frames: [LipPicture]) -> [LipPicture]? {
        guard !frames.isEmpty else { return nil }
        var okIndices: [Int] = []
        okIndices.reserveCapacity(frames.count)
        for (index, frame) in frames.enumerated() where frame.seen {
            guard frame.opening.isFinite,
                  frame.width.isFinite,
                  frame.mouthPixels.count == LipVoiceWeights.mouthPixelCount else {
                continue
            }
            okIndices.append(index)
        }
        guard okIndices.count >= 3 else { return nil }

        var result: [LipPicture] = []
        result.reserveCapacity(frames.count)
        var cursor = 0
        for index in frames.indices {
            while cursor < okIndices.count && okIndices[cursor] < index {
                cursor += 1
            }
            let frame = frames[index]
            let prevIdx = okIndices[max(cursor - 1, 0)]
            let nextIdx = okIndices[min(cursor, okIndices.count - 1)]

            let opening: Float
            let width: Float
            if frame.seen && frame.opening.isFinite && frame.width.isFinite {
                opening = frame.opening
                width = frame.width
            } else if prevIdx == nextIdx {
                opening = frames[prevIdx].opening
                width = frames[prevIdx].width
            } else {
                let frac = Float(index - prevIdx) / Float(nextIdx - prevIdx)
                opening = frames[prevIdx].opening + frac * (frames[nextIdx].opening - frames[prevIdx].opening)
                width = frames[prevIdx].width + frac * (frames[nextIdx].width - frames[prevIdx].width)
            }

            let pixels: [UInt8]
            if frame.mouthPixels.count == LipVoiceWeights.mouthPixelCount {
                pixels = frame.mouthPixels
            } else {
                let nearestIdx = (index - prevIdx) <= (nextIdx - index) ? prevIdx : nextIdx
                pixels = frames[nearestIdx].mouthPixels
            }

            result.append(LipPicture(seen: frame.seen, opening: opening, width: width, mouthPixels: pixels))
        }
        return result
    }
}

/// Row-major `[frameCount x dimension]` canonical embedding sequence at 25 fps.
public struct LipAudioEmbedding: Sendable, Equatable {
    public let values: [Float]
    public let frameCount: Int
    public let dimension: Int

    public init(values: [Float], frameCount: Int, dimension: Int = LipVoiceWeights.embeddingDimension) {
        self.values = values
        self.frameCount = frameCount
        self.dimension = dimension
    }

    public init(rows: [[Float]], dimension: Int = LipVoiceWeights.embeddingDimension) {
        guard !rows.isEmpty else {
            self.values = []
            self.frameCount = 0
            self.dimension = dimension
            return
        }
        let dim = rows[0].count
        var flat: [Float] = []
        flat.reserveCapacity(rows.count * dim)
        for row in rows {
            flat.append(contentsOf: row)
        }
        self.values = flat
        self.frameCount = rows.count
        self.dimension = dim
    }

    public subscript(frame: Int, channel: Int) -> Float {
        values[frame * dimension + channel]
    }
}

/// Running local correlation and variance outputs around every 25 fps picture
/// (`fuse.py:local`).
public struct LipLocalFit: Sendable, Equatable {
    public let correlation: [Double]
    public let covariance: [Double]
    public let lipStd: [Double]
    public let earStd: [Double]

    public static let empty = LipLocalFit(correlation: [], covariance: [], lipStd: [], earStd: [])

    public init(correlation: [Double], covariance: [Double], lipStd: [Double], earStd: [Double]) {
        self.correlation = correlation
        self.covariance = covariance
        self.lipStd = lipStd
        self.earStd = earStd
    }
}

/// Six per-80 ms lip features fed into `LipVoiceEvidence` (`fuse.py:lipfeat`):
/// `[seen, fit 2 s, fit 1 s, lip motion 1 s, opening now, opening motion 0.5 s]`.
public struct LipFeatureStep: Sendable, Equatable {
    public let faceSeen: Bool
    public let fit2s: Float
    public let fit1s: Float
    public let lipMotion1s: Float
    public let openingNow: Float
    public let openingMotion: Float

    public static let zero = LipFeatureStep(
        faceSeen: false,
        fit2s: 0,
        fit1s: 0,
        lipMotion1s: 0,
        openingNow: 0,
        openingMotion: 0
    )

    public init(
        faceSeen: Bool,
        fit2s: Float,
        fit1s: Float,
        lipMotion1s: Float,
        openingNow: Float,
        openingMotion: Float
    ) {
        self.faceSeen = faceSeen
        self.fit2s = fit2s
        self.fit1s = fit1s
        self.lipMotion1s = lipMotion1s
        self.openingNow = openingNow
        self.openingMotion = openingMotion
    }

    public var asFloatArray: [Float] {
        [faceSeen ? 1 : 0, fit2s, fit1s, lipMotion1s, openingNow, openingMotion]
    }
}

/// Pure linear lip-to-voice matcher and 80 ms lip-feature extractor.
///
/// Port of `simple.py` (`mel`, `ctx`), `own.py` (`lipin`, `earin`), `lin.py`
/// (`Lin`), and `fuse.py` (`local`, `lipfeat`). Uses no camera, Vision, or
/// AppKit APIs.
public struct LipVoiceMatcher: Sendable {
    public static let samplesPerPicture = 640 // 16 kHz / 25 fps
    public static let stftWindowSize = 400
    public static let stftHopSize = 160
    public static let stftPadSize = 200
    public static let fftSize = 512
    public static let fftBins = 257

    public let weights: LipVoiceWeights

    public init(weights: LipVoiceWeights) {
        self.weights = weights
    }

    // MARK: - Audio front-end (simple.py:mel, own.py:earin, lin.py:Lin.ear)

    /// Computes 20 log-mel bands at 25 fps from mono 16 kHz `[-1, 1]` PCM
    /// (`simple.py:mel`). Every picture averages 4 consecutive 10 ms STFT
    /// frames (`640` samples per picture); trailing partial pictures are dropped.
    public static func melBands(samples: [Float]) -> [[Double]] {
        let numPictures = samples.count / samplesPerPicture
        guard numPictures > 0 else { return [] }
        let numFrames = numPictures * 4
        let window = Self.hannWindow400
        let filterbank = Self.melFilterbank

        var result = Array(
            repeating: [Double](repeating: 0, count: LipVoiceWeights.melBandCount),
            count: numPictures
        )
        var real = [Double](repeating: 0, count: fftSize)
        var imag = [Double](repeating: 0, count: fftSize)
        var power = [Double](repeating: 0, count: fftBins)

        for frame in 0..<numFrames {
            let start = frame * stftHopSize - stftPadSize
            for i in 0..<fftSize {
                real[i] = 0
                imag[i] = 0
            }
            for i in 0..<stftWindowSize {
                let sampleIndex = start + i
                if sampleIndex >= 0 && sampleIndex < samples.count {
                    real[i] = Double(samples[sampleIndex]) * window[i]
                }
            }

            Self.fft512(&real, &imag)
            for k in 0..<fftBins {
                power[k] = real[k] * real[k] + imag[k] * imag[k]
            }

            let pictureIndex = frame / 4
            for band in 0..<LipVoiceWeights.melBandCount {
                var energy = 0.0
                for entry in filterbank[band] {
                    energy += power[entry.bin] * entry.weight
                }
                result[pictureIndex][band] += log(energy + 1e-5) * 0.25
            }
        }

        return result
    }

    /// Normalizes per-picture log-mel bands over the take (`own.py:earin`):
    /// `(a - mean) / (std + 0.3)` with population standard deviation.
    public static func normalizeEar(_ melBands: [[Double]]) -> [[Float]] {
        let count = melBands.count
        guard count > 0 else { return [] }
        let bands = LipVoiceWeights.melBandCount
        let invCount = 1.0 / Double(count)

        var mean = [Double](repeating: 0, count: bands)
        for row in melBands {
            for b in 0..<bands {
                mean[b] += row[b]
            }
        }
        for b in 0..<bands {
            mean[b] *= invCount
        }

        var variance = [Double](repeating: 0, count: bands)
        for row in melBands {
            for b in 0..<bands {
                let diff = row[b] - mean[b]
                variance[b] += diff * diff
            }
        }
        var invDenom = [Double](repeating: 0, count: bands)
        for b in 0..<bands {
            invDenom[b] = 1.0 / (sqrt(variance[b] * invCount) + 0.3)
        }

        var normalized: [[Float]] = []
        normalized.reserveCapacity(count)
        for row in melBands {
            var outRow = [Float](repeating: 0, count: bands)
            for b in 0..<bands {
                outRow[b] = Float((row[b] - mean[b]) * invDenom[b])
            }
            normalized.append(outRow)
        }
        return normalized
    }

    /// Projects normalized 20-band audio frames into 8-dim embeddings using `B`
    /// with `±1` frame context (`lin.py:Lin.ear`).
    public func earEmbedding(normalizedMel: [[Float]]) -> LipAudioEmbedding {
        let count = normalizedMel.count
        guard count > 0 else {
            return LipAudioEmbedding(values: [], frameCount: 0, dimension: LipVoiceWeights.embeddingDimension)
        }
        let bands = LipVoiceWeights.melBandCount
        let dim = LipVoiceWeights.embeddingDimension
        let radius = LipVoiceWeights.earContextRadius
        let proj = weights.earProjection

        var output = [Float](repeating: 0, count: count * dim)
        var acc = [Double](repeating: 0, count: dim)

        for t in 0..<count {
            for j in 0..<dim { acc[j] = 0 }
            var ctxCol = 0
            for delta in (-radius)...radius {
                let src = min(max(t + delta, 0), count - 1)
                let row = normalizedMel[src]
                for b in 0..<bands {
                    let x = Double(row[b])
                    let projBase = ctxCol * dim
                    for j in 0..<dim {
                        acc[j] += x * proj[projBase + j]
                    }
                    ctxCol += 1
                }
            }
            let outBase = t * dim
            for j in 0..<dim {
                output[outBase + j] = Float(acc[j])
            }
        }
        return LipAudioEmbedding(values: output, frameCount: count, dimension: dim)
    }

    public func earEmbedding(samples: [Float]) -> LipAudioEmbedding {
        let mel = Self.melBands(samples: samples)
        guard !mel.isEmpty else {
            return LipAudioEmbedding(values: [], frameCount: 0, dimension: LipVoiceWeights.embeddingDimension)
        }
        return earEmbedding(normalizedMel: Self.normalizeEar(mel))
    }

    // MARK: - Lip front-end (own.py:lipin, lin.py:Lin.lips)

    /// Normalizes 25 fps mouth geometry and 18x14 greyscale crops (`own.py:lipin`).
    /// Returns `nil` when fewer than 3 `seen` frames exist or any picture has
    /// invalid pixels/geometry.
    public static func normalizeLips(
        _ pictures: [LipPicture]
    ) -> (features: [[Float]], openings: [Float], seen: [Bool])? {
        let count = pictures.count
        guard count > 0 else { return nil }
        let pixelCount = LipVoiceWeights.mouthPixelCount
        var seenCount = 0
        for pic in pictures {
            guard pic.opening.isFinite,
                  pic.width.isFinite,
                  pic.mouthPixels.count == pixelCount else {
                return nil
            }
            if pic.seen { seenCount += 1 }
        }
        guard seenCount >= 3 else { return nil }

        let invCount = 1.0 / Double(count)
        var openSum = 0.0
        var widthSum = 0.0
        var pixelSum = [Double](repeating: 0, count: pixelCount)
        for pic in pictures {
            openSum += Double(pic.opening)
            widthSum += Double(pic.width)
            for k in 0..<pixelCount {
                pixelSum[k] += Double(pic.mouthPixels[k]) / 255.0
            }
        }
        let openMean = Float(openSum * invCount)
        let widthMean = Float(widthSum * invCount)
        let pixelMean = pixelSum.map { Float($0 * invCount) }

        var features: [[Float]] = []
        features.reserveCapacity(count)
        var openings: [Float] = []
        openings.reserveCapacity(count)
        var seen: [Bool] = []
        seen.reserveCapacity(count)

        let invGeoScale: Float = 1.0 / 0.03
        for pic in pictures {
            var row = [Float](repeating: 0, count: LipVoiceWeights.lipGeometryCount + pixelCount)
            row[0] = (pic.opening - openMean) * invGeoScale
            row[1] = (pic.width - widthMean) * invGeoScale
            for k in 0..<pixelCount {
                let norm = Float(pic.mouthPixels[k]) / 255.0
                row[2 + k] = (norm - pixelMean[k]) * 6.0
            }
            features.append(row)
            openings.append(pic.opening)
            seen.append(pic.seen)
        }
        return (features, openings, seen)
    }

    /// Projects normalized `[N x 254]` lip features into 8-dim embeddings using
    /// `V` (24 mouth PCs), `±4` frame context, and `A` (`lin.py:Lin.lips`).
    public func lipEmbedding(normalizedLips: [[Float]]) -> LipAudioEmbedding {
        let count = normalizedLips.count
        guard count > 0 else {
            return LipAudioEmbedding(values: [], frameCount: 0, dimension: LipVoiceWeights.embeddingDimension)
        }
        let pixelCount = LipVoiceWeights.mouthPixelCount
        let pcaCount = LipVoiceWeights.lipPCAComponents
        let frameDim = LipVoiceWeights.lipGeometryCount + pcaCount // 26
        let radius = LipVoiceWeights.lipContextRadius // 4
        let dim = LipVoiceWeights.embeddingDimension // 8
        let pca = weights.mouthPCA
        let proj = weights.lipProjection

        // Step 1: [opening, width, pixels @ V.T] -> [count x 26] Float32.
        var reduced = [Float](repeating: 0, count: count * frameDim)
        for t in 0..<count {
            let src = normalizedLips[t]
            let dstBase = t * frameDim
            reduced[dstBase] = src[0]
            reduced[dstBase + 1] = src[1]
            for c in 0..<pcaCount {
                let pcaBase = c * pixelCount
                var sum: Float = 0
                for k in 0..<pixelCount {
                    sum += src[2 + k] * pca[pcaBase + k]
                }
                reduced[dstBase + 2 + c] = sum
            }
        }

        // Step 2: ctx(reduced, 4) @ A -> [count x 8] Float32.
        var output = [Float](repeating: 0, count: count * dim)
        var acc = [Double](repeating: 0, count: dim)
        for t in 0..<count {
            for j in 0..<dim { acc[j] = 0 }
            var ctxCol = 0
            for delta in (-radius)...radius {
                let src = min(max(t + delta, 0), count - 1)
                let srcBase = src * frameDim
                for col in 0..<frameDim {
                    let x = Double(reduced[srcBase + col])
                    let projBase = ctxCol * dim
                    for j in 0..<dim {
                        acc[j] += x * proj[projBase + j]
                    }
                    ctxCol += 1
                }
            }
            let outBase = t * dim
            for j in 0..<dim {
                output[outBase + j] = Float(acc[j])
            }
        }
        return LipAudioEmbedding(values: output, frameCount: count, dimension: dim)
    }

    public func lipEmbedding(
        pictures: [LipPicture]
    ) -> (embedding: LipAudioEmbedding, openings: [Float], seen: [Bool])? {
        guard let normalized = Self.normalizeLips(pictures) else { return nil }
        return (
            embedding: lipEmbedding(normalizedLips: normalized.features),
            openings: normalized.openings,
            seen: normalized.seen
        )
    }

    // MARK: - Local fit and 80 ms lip features (fuse.py:local, fuse.py:lipfeat)

    /// Running fit of lips and sound around every 25 fps picture over
    /// `[max(i - halfWindow, 0), min(i + halfWindow + 1, n))` (`fuse.py:local`).
    public static func localFit(
        lips: LipAudioEmbedding,
        ear: LipAudioEmbedding,
        halfWindow: Int
    ) -> LipLocalFit {
        let n = min(lips.frameCount, ear.frameCount)
        let d = min(lips.dimension, ear.dimension)
        guard n > 0, d > 0 else { return .empty }

        var sumP = [Double](repeating: 0, count: (n + 1) * d)
        var sumQ = [Double](repeating: 0, count: (n + 1) * d)
        var sumPQ = [Double](repeating: 0, count: n + 1)
        var sumPP = [Double](repeating: 0, count: n + 1)
        var sumQQ = [Double](repeating: 0, count: n + 1)

        for i in 0..<n {
            let prevBase = i * d
            let nextBase = (i + 1) * d
            var pq = 0.0
            var pp = 0.0
            var qq = 0.0
            for j in 0..<d {
                let pv = Double(lips[i, j])
                let qv = Double(ear[i, j])
                sumP[nextBase + j] = sumP[prevBase + j] + pv
                sumQ[nextBase + j] = sumQ[prevBase + j] + qv
                pq += pv * qv
                pp += pv * pv
                qq += qv * qv
            }
            sumPQ[i + 1] = sumPQ[i] + pq
            sumPP[i + 1] = sumPP[i] + pp
            sumQQ[i + 1] = sumQQ[i] + qq
        }

        var corr = [Double](repeating: 0, count: n)
        var cov = [Double](repeating: 0, count: n)
        var lipStd = [Double](repeating: 0, count: n)
        var earStd = [Double](repeating: 0, count: n)

        for i in 0..<n {
            let u = max(i - halfWindow, 0)
            let w = min(i + halfWindow + 1, n)
            let invC = 1.0 / Double(w - u)
            let uBase = u * d
            let wBase = w * d

            var mpMq = 0.0
            var mpMp = 0.0
            var mqMq = 0.0
            for j in 0..<d {
                let mp = (sumP[wBase + j] - sumP[uBase + j]) * invC
                let mq = (sumQ[wBase + j] - sumQ[uBase + j]) * invC
                mpMq += mp * mq
                mpMp += mp * mp
                mqMq += mq * mq
            }

            let xy = (sumPQ[w] - sumPQ[u]) * invC - mpMq
            let xx = (sumPP[w] - sumPP[u]) * invC - mpMp
            let yy = (sumQQ[w] - sumQQ[u]) * invC - mqMq

            cov[i] = xy
            corr[i] = xy / sqrt(max(xx * yy, 1e-9))
            lipStd[i] = sqrt(max(xx, 0.0))
            earStd[i] = sqrt(max(yy, 0.0))
        }

        return LipLocalFit(correlation: corr, covariance: cov, lipStd: lipStd, earStd: earStd)
    }

    /// Computes per-80 ms lip features from precomputed embeddings, openings,
    /// and seen flags (`fuse.py:lipfeat`).
    public func lipFeatures(
        lipEmbedding: LipAudioEmbedding,
        openings: [Float],
        seen: [Bool],
        earEmbedding: LipAudioEmbedding,
        stepCount: Int,
        delayPictures: Int = 0
    ) -> [LipFeatureStep] {
        guard stepCount > 0 else { return [] }
        let zeros = [LipFeatureStep](repeating: .zero, count: stepCount)
        guard lipEmbedding.frameCount > 0,
              earEmbedding.frameCount > 0,
              openings.count == lipEmbedding.frameCount,
              seen.count == lipEmbedding.frameCount else {
            return zeros
        }

        let rolledLips: LipAudioEmbedding
        let rolledOpenings: [Float]
        let rolledSeen: [Bool]
        if delayPictures != 0 {
            rolledLips = Self.rollRows(lipEmbedding, by: delayPictures)
            rolledOpenings = Self.roll(openings, by: delayPictures)
            rolledSeen = Self.roll(seen, by: delayPictures)
        } else {
            rolledLips = lipEmbedding
            rolledOpenings = openings
            rolledSeen = seen
        }

        let f2 = Self.localFit(lips: rolledLips, ear: earEmbedding, halfWindow: 25)
        let f1 = Self.localFit(lips: rolledLips, ear: earEmbedding, halfWindow: 12)
        let m = f2.correlation.count
        guard m > 0 else { return zeros }

        var diff = [Double](repeating: 0, count: m)
        for i in 1..<m {
            diff[i] = abs(Double(rolledOpenings[i]) - Double(rolledOpenings[i - 1]))
        }

        // Exact zero-padded 13-tap boxcar (`np.convolve(x, ones(13)/13, 'full')[6:6+m]`),
        // avoiding the `np.convolve(..., 'same')` short-clip trap.
        var motion = [Double](repeating: 0, count: m)
        var seenSmooth = [Double](repeating: 0, count: m)
        for i in 0..<m {
            let lo = max(0, i - 6)
            let hi = min(m, i + 7)
            var dSum = 0.0
            var sSum = 0.0
            for k in lo..<hi {
                dSum += diff[k]
                if rolledSeen[k] { sSum += 1.0 }
            }
            motion[i] = dSum / 13.0
            seenSmooth[i] = sSum / 13.0
        }

        var output: [LipFeatureStep] = []
        output.reserveCapacity(stepCount)
        for step in 0..<stepCount {
            let j = min(step * 2, m - 1)
            if seenSmooth[j] > 0.7 {
                output.append(LipFeatureStep(
                    faceSeen: true,
                    fit2s: Float(f2.correlation[j]),
                    fit1s: Float(f1.correlation[j]),
                    lipMotion1s: Float(f1.lipStd[j] / 10.0),
                    openingNow: Float(Double(rolledOpenings[j]) * 10.0),
                    openingMotion: Float(motion[j] * 100.0)
                ))
            } else {
                output.append(.zero)
            }
        }
        return output
    }

    /// End-to-end 80 ms lip features from 25 fps `LipPicture`s and 16 kHz PCM
    /// (`fuse.py:lipfeat`). Returns all-zero steps when fewer than 3 frames see
    /// a face or audio is shorter than 40 ms.
    public func lipFeatures(
        pictures: [LipPicture],
        samples: [Float],
        stepCount: Int,
        delayPictures: Int = 0
    ) -> [LipFeatureStep] {
        guard stepCount > 0 else { return [] }
        guard let lips = lipEmbedding(pictures: pictures) else {
            return [LipFeatureStep](repeating: .zero, count: stepCount)
        }
        let ear = earEmbedding(samples: samples)
        return lipFeatures(
            lipEmbedding: lips.embedding,
            openings: lips.openings,
            seen: lips.seen,
            earEmbedding: ear,
            stepCount: stepCount,
            delayPictures: delayPictures
        )
    }

    // MARK: - Helpers

    private static func roll<T>(_ array: [T], by shift: Int) -> [T] {
        let count = array.count
        guard count > 0, shift != 0 else { return array }
        let modShift = ((shift % count) + count) % count
        guard modShift != 0 else { return array }
        var out: [T] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let src = (i - modShift + count) % count
            out.append(array[src])
        }
        return out
    }

    private static func rollRows(_ embedding: LipAudioEmbedding, by shift: Int) -> LipAudioEmbedding {
        let count = embedding.frameCount
        let dim = embedding.dimension
        guard count > 0, dim > 0, shift != 0 else { return embedding }
        let modShift = ((shift % count) + count) % count
        guard modShift != 0 else { return embedding }
        var out = [Float](repeating: 0, count: count * dim)
        for i in 0..<count {
            let src = (i - modShift + count) % count
            let srcBase = src * dim
            let dstBase = i * dim
            for j in 0..<dim {
                out[dstBase + j] = embedding.values[srcBase + j]
            }
        }
        return LipAudioEmbedding(values: out, frameCount: count, dimension: dim)
    }

    private struct MelFilterEntry: Sendable {
        let bin: Int
        let weight: Double
    }

    /// Symmetric 400-sample Hann window matching `np.hanning(400)`.
    private static let hannWindow400: [Double] = {
        let denom = Double(stftWindowSize - 1)
        return (0..<stftWindowSize).map { i in
            0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / denom)
        }
    }()

    /// Sparse 20-band triangular mel filterbank matching `simple.py:mel` (80-7600 Hz, 512 FFT, 16 kHz).
    private static let melFilterbank: [[MelFilterEntry]] = {
        func hzToMel(_ hz: Double) -> Double { 2595.0 * log10(1.0 + hz / 700.0) }
        let lowMel = hzToMel(80.0)
        let highMel = hzToMel(7600.0)
        let numEdges = LipVoiceWeights.melBandCount + 2
        let edges: [Double] = (0..<numEdges).map { i in
            let mel = lowMel + (highMel - lowMel) * Double(i) / Double(numEdges - 1)
            let hz = 700.0 * (pow(10.0, mel / 2595.0) - 1.0)
            return hz * Double(fftSize) / 16000.0
        }

        var bank: [[MelFilterEntry]] = []
        bank.reserveCapacity(LipVoiceWeights.melBandCount)
        for band in 0..<LipVoiceWeights.melBandCount {
            let a = edges[band]
            let b = edges[band + 1]
            let c = edges[band + 2]
            var entries: [MelFilterEntry] = []
            for k in 0..<fftBins {
                let kf = Double(k)
                let w = min((kf - a) / (b - a), (c - kf) / (c - b))
                if w > 0 {
                    entries.append(MelFilterEntry(bin: k, weight: w))
                }
            }
            bank.append(entries)
        }
        return bank
    }()

    /// Precomputed 9-bit reversal table for 512-point radix-2 FFT.
    private static let bitReverse512: [Int] = {
        (0..<fftSize).map { i in
            var x = i
            var r = 0
            for _ in 0..<9 {
                r = (r << 1) | (x & 1)
                x >>= 1
            }
            return r
        }
    }()

    /// Precomputed twiddle factors (`cos`, `sin` for `-2*pi*k/len`) per radix-2 stage.
    private static let twiddles512: [(cos: [Double], sin: [Double])] = {
        var stages: [(cos: [Double], sin: [Double])] = []
        var len = 2
        while len <= fftSize {
            let half = len >> 1
            let angleStep = -2.0 * Double.pi / Double(len)
            var cs = [Double](repeating: 0, count: half)
            var sn = [Double](repeating: 0, count: half)
            for j in 0..<half {
                let angle = angleStep * Double(j)
                cs[j] = cos(angle)
                sn[j] = sin(angle)
            }
            stages.append((cos: cs, sin: sn))
            len <<= 1
        }
        return stages
    }()

    /// In-place 512-point radix-2 Cooley-Tukey FFT matching `np.fft.rfft(x, 512)` on bins `0...256`.
    private static func fft512(_ real: inout [Double], _ imag: inout [Double]) {
        let bitRev = Self.bitReverse512
        for i in 0..<fftSize {
            let j = bitRev[i]
            if i < j {
                real.swapAt(i, j)
                imag.swapAt(i, j)
            }
        }

        let stages = Self.twiddles512
        var len = 2
        var stageIndex = 0
        while len <= fftSize {
            let half = len >> 1
            let cs = stages[stageIndex].cos
            let sn = stages[stageIndex].sin
            var start = 0
            while start < fftSize {
                for j in 0..<half {
                    let uIdx = start + j
                    let vIdx = uIdx + half
                    let vr = real[vIdx]
                    let vi = imag[vIdx]
                    let tr = cs[j] * vr - sn[j] * vi
                    let ti = sn[j] * vr + cs[j] * vi
                    real[vIdx] = real[uIdx] - tr
                    imag[vIdx] = imag[uIdx] - ti
                    real[uIdx] += tr
                    imag[uIdx] += ti
                }
                start += len
            }
            len <<= 1
            stageIndex += 1
        }
    }
}

@preconcurrency import AVFoundation
import Compression
import CoreMedia
import CoreVideo
import DictationCore
import Foundation
import ImageIO
import ORE

/// Diagnostic report produced by `asr-bench camera-check FILM_OR_CUTS WAV`.
///
/// Contains strictly numeric timing, offset, rate, and mouth-cut geometry metrics
/// — never dictated words, pictures, or sound. Encodes to a single JSON line.
public struct CameraCheckReport: Sendable, Equatable, Codable {
    public let file: String
    public let wav: String
    public let offsetMs: Double?
    public let offsetCertainty: Double?
    public let offsetSure: Bool
    public let peakCorr: Double?
    public let zeroCorr: Double?
    public let syncScoreRaw: Double?
    public let syncScoreRepaired: Double?
    public let fps: Double
    public let frameCount: Int
    public let repeats: Int
    public let repeatShare: Double
    public let jitterMs: Double
    public let mouthWidthPx: Double?
    public let mouthCenterX: Double?
    public let mouthCenterY: Double?
    public let tiltDeg: Double?
    public let brightnessMean: Double?
    public let brightnessStd: Double?
    public let seenShare: Double

    enum CodingKeys: String, CodingKey {
        case file
        case wav
        case offsetMs = "offset_ms"
        case offsetCertainty = "offset_certainty"
        case offsetSure = "offset_sure"
        case peakCorr = "peak_corr"
        case zeroCorr = "zero_corr"
        case syncScoreRaw = "sync_score_raw"
        case syncScoreRepaired = "sync_score_repaired"
        case fps
        case frameCount = "frame_count"
        case repeats
        case repeatShare = "repeat_share"
        case jitterMs = "jitter_ms"
        case mouthWidthPx = "mouth_width_px"
        case mouthCenterX = "mouth_center_x"
        case mouthCenterY = "mouth_center_y"
        case tiltDeg = "tilt_deg"
        case brightnessMean = "brightness_mean"
        case brightnessStd = "brightness_std"
        case seenShare = "seen_share"
    }

    public func jsonLine() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Pure-Swift `.npz` and local-video camera diagnostic engine backing
/// `asr-bench camera-check FILM_OR_CUTS WAV`.
public enum CameraCheck {
    public enum Failure: Error, Sendable, Equatable {
        case unreadableFile(String)
        case invalidArchive(String)
        case invalidNpy(String)
        case noVideoTrack(String)
        case unreadableAudio(String)
    }

    /// Consecutive frame MAE ceiling (0..255 greyscale) counting as a repeated picture.
    /// Real silent listening faces in AMI `films/*_L*.npz` stay well above 1.0 grey levels
    /// (and real webcams carry even higher sensor noise), while driver/codec repeats are ~0.0.
    public static let repeatFrameMaxMAE: Double = 0.5

    public struct MouthPoint: Sendable, Equatable {
        public let opening: Float
        public let width: Float

        public init(opening: Float, width: Float) {
            self.opening = opening
            self.width = width
        }
    }

    /// Decoded sequence of 88x88 cuts, timestamps, repeat flags, and optional landmarks.
    public struct CutSequence: Sendable {
        public let timestamps: [Double]
        public let crops88: [UInt8]  // frameCount * 7744
        public let seen: [UInt8]     // frameCount
        public let points: [MouthPoint]?
        public let isRepeat: [Bool]  // frameCount
        public let mouthWidthPx: [Double]
        public let mouthCenterX: [Double]
        public let mouthCenterY: [Double]
        public let tiltDeg: [Double]
        public let brightnessMean: [Double]
        public let brightnessStd: [Double]

        public init(
            timestamps: [Double],
            crops88: [UInt8],
            seen: [UInt8],
            points: [MouthPoint]?,
            isRepeat: [Bool],
            mouthWidthPx: [Double],
            mouthCenterX: [Double],
            mouthCenterY: [Double],
            tiltDeg: [Double],
            brightnessMean: [Double],
            brightnessStd: [Double]
        ) {
            self.timestamps = timestamps
            self.crops88 = crops88
            self.seen = seen
            self.points = points
            self.isRepeat = isRepeat
            self.mouthWidthPx = mouthWidthPx
            self.mouthCenterX = mouthCenterX
            self.mouthCenterY = mouthCenterY
            self.tiltDeg = tiltDeg
            self.brightnessMean = brightnessMean
            self.brightnessStd = brightnessStd
        }

        public var frameCount: Int { seen.count }
    }

    /// Runs the full camera-check inspection on one film/cuts file and one WAV file.
    public static func inspect(
        filmOrCutsURL: URL,
        wavURL: URL,
        syncWeightsURL: URL? = nil
    ) async throws -> CameraCheckReport {
        let ext = filmOrCutsURL.pathExtension.lowercased()
        let seq: CutSequence
        if ext == "npz" {
            seq = try loadNPZ(url: filmOrCutsURL)
        } else {
            #if canImport(AVFoundation) && canImport(CoreVideo) && canImport(Vision)
            seq = try await loadVideo(url: filmOrCutsURL)
            #else
            throw Failure.unreadableFile("Video decoding requires macOS AVFoundation/Vision")
            #endif
        }

        let audioReader = AudioFileReader()
        let pcm16k: [Float]
        do {
            pcm16k = try audioReader.samples(from: wavURL)
        } catch {
            throw Failure.unreadableAudio(String(describing: error))
        }

        let weightsURL = syncWeightsURL ?? discoverSyncWeights(near: filmOrCutsURL)
        return analyze(
            fileLabel: filmOrCutsURL.path,
            wavLabel: wavURL.path,
            sequence: seq,
            pcm16k: pcm16k,
            syncWeightsURL: weightsURL
        )
    }

    /// Pure in-memory analysis entry point (also used directly by unit tests).
    public static func analyze(
        fileLabel: String,
        wavLabel: String,
        sequence seq: CutSequence,
        pcm16k: [Float],
        syncWeightsURL: URL?
    ) -> CameraCheckReport {
        let frameCount = seq.frameCount
        let seenCount = seq.seen.reduce(0) { $0 + ($1 != 0 ? 1 : 0) }
        let seenShare = frameCount > 0 ? Double(seenCount) / Double(frameCount) : 0.0
        let repeatCount = seq.isRepeat.reduce(0) { $0 + ($1 ? 1 : 0) }
        let repeatShare = frameCount > 1 ? Double(repeatCount) / Double(frameCount - 1) : 0.0
        let (fps, jitterMs) = measureRateAndJitter(timestamps: seq.timestamps)

        // Resample onto the 25 Hz (40 ms) timeline strictly by timestamp, skipping repeated frames.
        let grid = resampleTo25Hz(sequence: seq, audioSampleCount: pcm16k.count)

        var offsetMs: Double?
        var offsetCertainty: Double?
        var offsetSure = false
        var peakCorr: Double?
        var zeroCorr: Double?
        var syncScoreRaw: Double?
        var syncScoreRepaired: Double?

        if let weightsURL = syncWeightsURL, grid.frameCount > 0, !pcm16k.isEmpty {
            var errPtr: UnsafePointer<CChar>?
            if let model = weightsURL.path.withCString({ ore_sync_model_open($0, &errPtr) }) {
                defer { ore_sync_model_close(model) }
                if let session = ore_sync_open(model) {
                    defer { ore_sync_close(session) }
                    var est = ore_sync_offset_result()
                    let rc: ore_status = pcm16k.withUnsafeBufferPointer { pcmBuf in
                        grid.crops88.withUnsafeBufferPointer { cropBuf in
                            grid.seen.withUnsafeBufferPointer { seenBuf in
                                if let pts = grid.points {
                                    return pts.withUnsafeBufferPointer { ptBuf in
                                        ore_sync_offset_estimate_crop88(
                                            session,
                                            pcmBuf.baseAddress,
                                            Int32(pcmBuf.count),
                                            cropBuf.baseAddress,
                                            seenBuf.baseAddress,
                                            ptBuf.baseAddress,
                                            Int32(grid.frameCount),
                                            nil,
                                            &est
                                        )
                                    }
                                } else {
                                    return ore_sync_offset_estimate_crop88(
                                        session,
                                        pcmBuf.baseAddress,
                                        Int32(pcmBuf.count),
                                        cropBuf.baseAddress,
                                        seenBuf.baseAddress,
                                        nil,
                                        Int32(grid.frameCount),
                                        nil,
                                        &est
                                    )
                                }
                            }
                        }
                    }
                    if rc == ORE_OK {
                        offsetMs = roundTo(Double(est.shift_ms), places: 1)
                        offsetCertainty = roundTo(Double(est.certainty), places: 2)
                        offsetSure = est.is_sure != 0
                        peakCorr = roundTo(Double(est.peak_corr), places: 4)
                        zeroCorr = roundTo(Double(est.zero_corr), places: 4)

                        var scRaw = ore_sync_offset_match_score()
                        var scRep = ore_sync_offset_match_score()
                        let rawOK: ore_status = scoreGrid(
                            session: session,
                            pcm16k: pcm16k,
                            grid: grid,
                            repairShiftMs: 0,
                            out: &scRaw
                        )
                        let repOK: ore_status = scoreGrid(
                            session: session,
                            pcm16k: pcm16k,
                            grid: grid,
                            repairShiftMs: est.shift_ms,
                            out: &scRep
                        )
                        if rawOK == ORE_OK, scRaw.seen_frames > 0 {
                            syncScoreRaw = roundTo(Double(scRaw.mean_sync_score), places: 4)
                        }
                        if repOK == ORE_OK, scRep.seen_frames > 0 {
                            syncScoreRepaired = roundTo(Double(scRep.mean_sync_score), places: 4)
                        }
                    }
                }
            }
        }

        return CameraCheckReport(
            file: fileLabel,
            wav: wavLabel,
            offsetMs: offsetMs,
            offsetCertainty: offsetCertainty,
            offsetSure: offsetSure,
            peakCorr: peakCorr,
            zeroCorr: zeroCorr,
            syncScoreRaw: syncScoreRaw,
            syncScoreRepaired: syncScoreRepaired,
            fps: roundTo(fps, places: 2),
            frameCount: frameCount,
            repeats: repeatCount,
            repeatShare: roundTo(repeatShare, places: 4),
            jitterMs: roundTo(jitterMs, places: 2),
            mouthWidthPx: medianOrNil(seq.mouthWidthPx).map { roundTo($0, places: 2) },
            mouthCenterX: medianOrNil(seq.mouthCenterX).map { roundTo($0, places: 2) },
            mouthCenterY: medianOrNil(seq.mouthCenterY).map { roundTo($0, places: 2) },
            tiltDeg: medianOrNil(seq.tiltDeg).map { roundTo($0, places: 2) },
            brightnessMean: meanOrNil(seq.brightnessMean).map { roundTo($0, places: 2) },
            brightnessStd: meanOrNil(seq.brightnessStd).map { roundTo($0, places: 2) },
            seenShare: roundTo(seenShare, places: 4)
        )
    }

    private struct Grid25Hz {
        let frameCount: Int
        let crops88: [UInt8]
        let seen: [UInt8]
        let points: [ore_sync_mouth_points]?
    }

    /// Places unique (non-repeated) frames onto the 25 Hz (40 ms) half-open clock grid
    /// strictly by timestamp, never counting frames as time and never duplicating a frame.
    private static func resampleTo25Hz(sequence seq: CutSequence, audioSampleCount: Int) -> Grid25Hz {
        let pxPer = Int(ORE_MOUTH_CUT_PIXELS)
        let audioFrames = max(0, (audioSampleCount + Int(ORE_SYNC_HOP_SAMPLES) - 1) / Int(ORE_SYNC_HOP_SAMPLES))
        guard seq.frameCount > 0, let firstT = seq.timestamps.first else {
            return Grid25Hz(frameCount: 0, crops88: [], seen: [], points: nil)
        }
        let lastT = seq.timestamps.last ?? firstT
        let videoFrames = max(1, Int(floor((lastT - firstT) * 25.0 + 0.5)) + 1)
        let nSlots = min(max(audioFrames, videoFrames), 15_000)
        guard nSlots > 0 else {
            return Grid25Hz(frameCount: 0, crops88: [], seen: [], points: nil)
        }

        var crops = [UInt8](repeating: 0, count: nSlots * pxPer)
        var seen = [UInt8](repeating: 0, count: nSlots)
        var bestDist = [Double](repeating: .infinity, count: nSlots)
        var outPts = seq.points != nil ? [ore_sync_mouth_points](repeating: ore_sync_mouth_points(opening: 0, width: 0.25), count: nSlots) : nil

        let grid = LipPictureGrid(start: firstT, fps: 25.0)
        for i in 0..<seq.frameCount {
            // A repeated picture is not a new one.
            if i < seq.isRepeat.count, seq.isRepeat[i] { continue }
            let t = seq.timestamps[i]
            guard let slot = grid.slot(at: t), slot >= 0, slot < nSlots else { continue }
            let dist = grid.distance(of: t, from: slot)
            guard dist < bestDist[slot] else { continue }
            bestDist[slot] = dist
            let dstOff = slot * pxPer
            if seq.seen[i] != 0 {
                let srcOff = i * pxPer
                crops.replaceSubrange(dstOff..<(dstOff + pxPer), with: seq.crops88[srcOff..<(srcOff + pxPer)])
                seen[slot] = 1
                if let srcPts = seq.points, i < srcPts.count {
                    outPts?[slot] = ore_sync_mouth_points(opening: srcPts[i].opening, width: srcPts[i].width)
                }
            } else {
                crops.replaceSubrange(dstOff..<(dstOff + pxPer), with: repeatElement(UInt8(0), count: pxPer))
                seen[slot] = 0
            }
        }
        return Grid25Hz(frameCount: nSlots, crops88: crops, seen: seen, points: outPts)
    }

    private static func scoreGrid(
        session: OpaquePointer,
        pcm16k: [Float],
        grid: Grid25Hz,
        repairShiftMs: Float,
        out: inout ore_sync_offset_match_score
    ) -> ore_status {
        pcm16k.withUnsafeBufferPointer { pcmBuf in
            grid.crops88.withUnsafeBufferPointer { cropBuf in
                grid.seen.withUnsafeBufferPointer { seenBuf in
                    if let pts = grid.points {
                        return pts.withUnsafeBufferPointer { ptBuf in
                            ore_sync_offset_score_crop88(
                                session,
                                pcmBuf.baseAddress,
                                Int32(pcmBuf.count),
                                cropBuf.baseAddress,
                                seenBuf.baseAddress,
                                ptBuf.baseAddress,
                                Int32(grid.frameCount),
                                repairShiftMs,
                                &out
                            )
                        }
                    } else {
                        return ore_sync_offset_score_crop88(
                            session,
                            pcmBuf.baseAddress,
                            Int32(pcmBuf.count),
                            cropBuf.baseAddress,
                            seenBuf.baseAddress,
                            nil,
                            Int32(grid.frameCount),
                            repairShiftMs,
                            &out
                        )
                    }
                }
            }
        }
    }

    // MARK: - Sync weights discovery

    public static func discoverSyncWeights(near url: URL? = nil) -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["WAI_SYNC_WEIGHTS"], !env.isEmpty {
            candidates.append(env)
        }
        let cwd = fm.currentDirectoryPath
        candidates.append("\(cwd)/sync/bt_sync.bin")
        candidates.append("\(cwd)/bt_sync.bin")
        candidates.append("\(cwd)/../sync/bt_sync.bin")
        if let url {
            let dir = url.deletingLastPathComponent().path
            candidates.append("\(dir)/bt_sync.bin")
            candidates.append("\(dir)/../sync/bt_sync.bin")
        }
        if let modelDir = ProcessInfo.processInfo.environment["WAI_ASR_MODEL_DIR"], !modelDir.isEmpty {
            candidates.append("\(modelDir)/bt_sync.bin")
        }
        for path in candidates {
            if fm.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    // MARK: - Video reader (AVFoundation + OreMouthFinder, local-file only)

    #if canImport(AVFoundation) && canImport(CoreVideo) && canImport(Vision)
    public static func loadVideo(url: URL) async throws -> CutSequence {
        let asset: AVURLAsset
        do {
            asset = try LocalAudioAsset.make(url: url)
        } catch {
            throw Failure.unreadableFile("Cannot open local video \(url.path): \(error)")
        }
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw Failure.noVideoTrack(url.path)
        }
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw Failure.unreadableFile("AVAssetReader failed: \(error.localizedDescription)")
        }
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw Failure.unreadableFile("Cannot add video output for \(url.path)")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw Failure.unreadableFile(reader.error?.localizedDescription ?? "Failed to start reading video")
        }

        let orientation = cgOrientation(for: try await track.load(.preferredTransform))
        // Refresh Vision frequently during offline inspection so mouth width/center/tilt stay exact.
        let finder = OreMouthFinder(config: OreMouthFinderConfig(maxVisionInterval: 5))
        let pxPer = Int(ORE_MOUTH_CUT_PIXELS)

        var timestamps: [Double] = []
        var crops88: [UInt8] = []
        var seen: [UInt8] = []
        var points: [MouthPoint] = []
        var isRepeat: [Bool] = []
        var mouthWidths: [Double] = []
        var centerXs: [Double] = []
        var centerYs: [Double] = []
        var tilts: [Double] = []
        var bMeans: [Double] = []
        var bStds: [Double] = []
        var prevCut: [UInt8]?
        var prevThumb: [UInt8]?

        while reader.status == .reading {
            guard let sb = output.copyNextSampleBuffer() else { break }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            let ts = (pts.isValid && !pts.isIndefinite) ? CMTimeGetSeconds(pts) : (timestamps.last.map { $0 + 0.04 } ?? 0.0)
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }

            let thumb = sampleFrameThumbnail(pb)
            let out = autoreleasepool {
                finder.process(pixelBuffer: pb, timestampSeconds: ts, orientation: orientation)
            }

            let repeated: Bool
            if out.hasFace, let prev = prevCut {
                repeated = EyesFreshnessGuard.meanAbsDiff(out.cut88x88, prev) <= repeatFrameMaxMAE
            } else if let tNow = thumb, let tPrev = prevThumb {
                repeated = EyesFreshnessGuard.meanAbsDiff(tNow, tPrev) <= repeatFrameMaxMAE
            } else {
                repeated = false
            }

            timestamps.append(ts)
            isRepeat.append(repeated)
            if out.hasFace && out.cut88x88.count == pxPer {
                crops88.append(contentsOf: out.cut88x88)
                seen.append(1)
                points.append(MouthPoint(opening: out.mouthOpeningNormalized, width: out.mouthWidthNormalized))
                if !repeated {
                    if out.mouthWidthCutPx > 1.0 { mouthWidths.append(Double(out.mouthWidthCutPx)) }
                    centerXs.append(Double(out.mouthCenterCutX))
                    centerYs.append(Double(out.mouthCenterCutY))
                    tilts.append(Double(out.residualTiltDeg))
                    let (mu, sd) = cutBrightness(out.cut88x88, offset: 0)
                    bMeans.append(mu)
                    bStds.append(sd)
                }
                prevCut = out.cut88x88
            } else {
                crops88.append(contentsOf: repeatElement(UInt8(0), count: pxPer))
                seen.append(0)
                points.append(MouthPoint(opening: 0, width: 0.25))
                prevCut = nil
            }
            prevThumb = thumb
        }

        return CutSequence(
            timestamps: timestamps,
            crops88: crops88,
            seen: seen,
            points: points,
            isRepeat: isRepeat,
            mouthWidthPx: mouthWidths,
            mouthCenterX: centerXs,
            mouthCenterY: centerYs,
            tiltDeg: tilts,
            brightnessMean: bMeans,
            brightnessStd: bStds
        )
    }

    private static func cgOrientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        let angle = atan2(t.b, t.a) * 180.0 / .pi
        if abs(angle - 90) < 45 { return .right }
        if abs(angle + 90) < 45 { return .left }
        if abs(abs(angle) - 180) < 45 { return .down }
        return .up
    }

    /// Tiny 16x12 luma thumbnail from a BGRA pixel buffer for unseen-frame repeat detection.
    private static func sampleFrameThumbnail(_ pb: CVPixelBuffer) -> [UInt8]? {
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let stride = CVPixelBufferGetBytesPerRow(pb)
        guard w >= 16, h >= 12 else { return nil }
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 0, count: 16 * 12)
        for ry in 0..<12 {
            let y = (ry * h) / 12
            let row = y * stride
            for rx in 0..<16 {
                let x = (rx * w) / 16
                let p = row + x * 4
                let b = Int(ptr[p]), g = Int(ptr[p + 1]), r = Int(ptr[p + 2])
                out[ry * 16 + rx] = UInt8((r * 4899 + g * 9617 + b * 1868 + 8192) >> 14)
            }
        }
        return out
    }
    #endif

    // MARK: - Pure-Swift NPZ / NPY loader (zero network, zero Data(contentsOf:))

    public static func loadNPZ(url: URL) throws -> CutSequence {
        let rawBytes = try readFileBytes(url: url)
        let entries = try parseZIP(rawBytes)
        guard let lipBytes = entries["lip.npy"] else {
            throw Failure.invalidArchive("Missing lip.npy in \(url.path)")
        }
        let lipArr = try parseNPY(lipBytes)
        guard lipArr.dtype == "|u1", lipArr.shape.count == 3,
              (lipArr.shape[1] == 96 && lipArr.shape[2] == 96) || (lipArr.shape[1] == 88 && lipArr.shape[2] == 88) else {
            throw Failure.invalidNpy("Unsupported lip.npy format \(lipArr.dtype) \(lipArr.shape)")
        }
        let T = lipArr.shape[0]
        let side = lipArr.shape[1]
        let margin = (side - 88) / 2
        let pxPer = 88 * 88

        var seen = [UInt8](repeating: 1, count: T)
        if let seenBytes = entries["seen.npy"] {
            let seenArr = try parseNPY(seenBytes)
            if seenArr.shape.first == T, seenArr.payload.count >= T {
                for t in 0..<T {
                    seen[t] = seenArr.payload[seenArr.payload.startIndex + t] != 0 ? 1 : 0
                }
            }
        }

        var timestamps = (0..<T).map { Double($0) * 0.04 }
        if let tsBytes = entries["ts.npy"] ?? entries["timestamps.npy"] {
            let tsArr = try parseNPY(tsBytes)
            if tsArr.shape.first == T {
                if tsArr.dtype == "<f8", tsArr.payload.count >= T * 8 {
                    for t in 0..<T {
                        timestamps[t] = readFloat64LE(tsArr.payload, at: t * 8)
                    }
                } else if tsArr.dtype == "<f4", tsArr.payload.count >= T * 4 {
                    for t in 0..<T {
                        timestamps[t] = Double(readFloat32LE(tsArr.payload, at: t * 4))
                    }
                }
            }
        }

        // Extract 88x88 inner crops [4..<92, 4..<92] (or copy 88x88 directly).
        var crops88 = [UInt8](repeating: 0, count: T * pxPer)
        var isRepeat = [Bool](repeating: false, count: T)
        var bMeans: [Double] = []
        var bStds: [Double] = []
        var darkCX: [Double] = []
        var darkCY: [Double] = []
        var prevCut: [UInt8]?
        var curCut = [UInt8](repeating: 0, count: pxPer)

        let baseIdx = lipArr.payload.startIndex
        for t in 0..<T {
            if seen[t] == 0 {
                prevCut = nil
                continue
            }
            let frameBase = baseIdx + t * side * side
            let dstBase = t * pxPer
            for r in 0..<88 {
                let srcRow = frameBase + (r + margin) * side + margin
                let dstRow = r * 88
                for c in 0..<88 {
                    let v = lipArr.payload[srcRow + c]
                    curCut[dstRow + c] = v
                    crops88[dstBase + dstRow + c] = v
                }
            }
            let rep: Bool
            if let prev = prevCut {
                rep = EyesFreshnessGuard.meanAbsDiff(curCut, prev) <= repeatFrameMaxMAE
            } else {
                rep = false
            }
            isRepeat[t] = rep
            if !rep {
                let (mu, sd) = cutBrightness(curCut, offset: 0)
                bMeans.append(mu)
                bStds.append(sd)
                if let center = darkMouthCentroid88(curCut, mean: mu, std: sd) {
                    darkCX.append(center.x)
                    darkCY.append(center.y)
                }
            }
            prevCut = curCut
        }

        // Optional pts.npy (T, 22) legacy22Floats -> exact mouth width, tilt, and ore_sync points!
        var points: [MouthPoint]?
        var mouthWidths: [Double] = []
        var tilts: [Double] = []
        if let ptsBytes = entries["pts.npy"] {
            let ptsArr = try parseNPY(ptsBytes)
            if ptsArr.shape.count == 2, ptsArr.shape[0] == T, ptsArr.shape[1] >= 21,
               (ptsArr.dtype == "<f2" || ptsArr.dtype == "<f4") {
                let elemBytes = ptsArr.dtype == "<f2" ? 2 : 4
                let rowBytes = ptsArr.shape[1] * elemBytes
                var ptsOut = [MouthPoint](repeating: MouthPoint(opening: 0, width: 0.25), count: T)
                // Canonical inter-eye span on 256x256 face reference (ore_mouth_cut.c k_ref_x/y).
                let canonicalInterEye = hypot(156.361 - 102.074, 93.578 - 94.272)

                for t in 0..<T where seen[t] != 0 {
                    let rowOff = t * rowBytes
                    func val(_ k: Int) -> Double {
                        if elemBytes == 2 {
                            return Double(halfToFloat(readUInt16LE(ptsArr.payload, at: rowOff + k * 2)))
                        }
                        return Double(readFloat32LE(ptsArr.payload, at: rowOff + k * 4))
                    }
                    let bw = max(val(2), 1.0)
                    let bh = max(val(3), 1.0)
                    let mlX = val(7), mlY = val(8), mrX = val(9), mrY = val(10)
                    let itX = val(11), itY = val(12), ibX = val(13), ibY = val(14)
                    let leX = val(17), leY = val(18), reX = val(19), reY = val(20)
                    let mw = hypot(mrX - mlX, mrY - mlY)
                    let mo = hypot(ibX - itX, ibY - itY)
                    let ed = hypot(reX - leX, reY - leY)
                    ptsOut[t] = MouthPoint(opening: Float(mo / bh), width: Float(mw / bw))
                    if !isRepeat[t], ed > 1.0, mw > 1.0 {
                        mouthWidths.append(mw * (canonicalInterEye / ed))
                        let eyeAng = atan2(reY - leY, reX - leX)
                        let mouthAng = atan2(mrY - mlY, mrX - mlX)
                        var diff = (mouthAng - eyeAng) * 180.0 / .pi
                        while diff > 180 { diff -= 360 }
                        while diff < -180 { diff += 360 }
                        tilts.append(diff)
                    }
                }
                points = ptsOut
            }
        }

        return CutSequence(
            timestamps: timestamps,
            crops88: crops88,
            seen: seen,
            points: points,
            isRepeat: isRepeat,
            mouthWidthPx: mouthWidths,
            mouthCenterX: darkCX,
            mouthCenterY: darkCY,
            tiltDeg: tilts,
            brightnessMean: bMeans,
            brightnessStd: bStds
        )
    }

    // MARK: - Low-level helpers

    private static func readFileBytes(url: URL) throws -> Data {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            return try handle.readToEnd() ?? Data()
        } catch {
            throw Failure.unreadableFile("\(url.path): \(error.localizedDescription)")
        }
    }

    private struct NPYArray {
        let dtype: String
        let shape: [Int]
        let payload: Data
    }

    private static func parseZIP(_ data: Data) throws -> [String: Data] {
        let n = data.count
        guard n >= 22 else { throw Failure.invalidArchive("File too short for ZIP") }
        // Locate End-Of-Central-Directory record (0x06054b50).
        let minPos = max(0, n - 65_557)
        var eocd = -1
        var i = n - 22
        while i >= minPos {
            if data[i] == 0x50, data[i + 1] == 0x4b, data[i + 2] == 0x05, data[i + 3] == 0x06 {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0 else { throw Failure.invalidArchive("ZIP EOCD signature not found") }
        let entryCount = Int(readUInt16LE(data, at: eocd + 10))
        let cdOffset = Int(readUInt32LE(data, at: eocd + 16))
        guard cdOffset >= 0, cdOffset < n else { throw Failure.invalidArchive("Invalid ZIP central directory") }

        var result: [String: Data] = [:]
        var pos = cdOffset
        for _ in 0..<entryCount {
            guard pos + 46 <= n, readUInt32LE(data, at: pos) == 0x02014b50 else {
                throw Failure.invalidArchive("Corrupted ZIP central directory entry")
            }
            let method = readUInt16LE(data, at: pos + 10)
            let compSize = Int(readUInt32LE(data, at: pos + 20))
            let uncompSize = Int(readUInt32LE(data, at: pos + 24))
            let nameLen = Int(readUInt16LE(data, at: pos + 28))
            let extraLen = Int(readUInt16LE(data, at: pos + 30))
            let commentLen = Int(readUInt16LE(data, at: pos + 32))
            let localOff = Int(readUInt32LE(data, at: pos + 42))
            guard pos + 46 + nameLen <= n else { throw Failure.invalidArchive("Truncated ZIP entry name") }
            let name = String(decoding: data[(pos + 46)..<(pos + 46 + nameLen)], as: UTF8.self)
            pos += 46 + nameLen + extraLen + commentLen

            guard localOff + 30 <= n, readUInt32LE(data, at: localOff) == 0x04034b50 else {
                throw Failure.invalidArchive("Invalid ZIP local header for \(name)")
            }
            let lNameLen = Int(readUInt16LE(data, at: localOff + 26))
            let lExtraLen = Int(readUInt16LE(data, at: localOff + 28))
            let payloadStart = localOff + 30 + lNameLen + lExtraLen
            let payloadEnd = payloadStart + compSize
            guard payloadEnd <= n else { throw Failure.invalidArchive("Truncated ZIP payload for \(name)") }

            if method == 0 {
                result[name] = data.subdata(in: payloadStart..<payloadEnd)
            } else if method == 8 {
                if uncompSize == 0 {
                    result[name] = Data()
                } else {
                    var dst = Data(count: uncompSize)
                    let decodedCount = dst.withUnsafeMutableBytes { dstRaw -> Int in
                        data.withUnsafeBytes { srcRaw -> Int in
                            guard let dstPtr = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                  let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                return 0
                            }
                            return compression_decode_buffer(
                                dstPtr, uncompSize,
                                srcBase.advanced(by: payloadStart), compSize,
                                nil,
                                COMPRESSION_ZLIB
                            )
                        }
                    }
                    guard decodedCount == uncompSize else {
                        throw Failure.invalidArchive("DEFLATE decode failed for \(name): got \(decodedCount) expected \(uncompSize)")
                    }
                    result[name] = dst
                }
            } else {
                throw Failure.invalidArchive("Unsupported ZIP compression method \(method) for \(name)")
            }
        }
        return result
    }

    private static func parseNPY(_ data: Data) throws -> NPYArray {
        guard data.count >= 10,
              data[0] == 0x93,
              data[1] == 0x4e, data[2] == 0x55, data[3] == 0x4d, data[4] == 0x50, data[5] == 0x59 else {
            throw Failure.invalidNpy("Invalid NPY magic")
        }
        let major = data[6]
        let hdrLen: Int
        let hdrStart: Int
        if major == 1 {
            hdrLen = Int(readUInt16LE(data, at: 8))
            hdrStart = 10
        } else {
            guard data.count >= 12 else { throw Failure.invalidNpy("Truncated NPY v2 header") }
            hdrLen = Int(readUInt32LE(data, at: 8))
            hdrStart = 12
        }
        let payloadStart = hdrStart + hdrLen
        guard payloadStart <= data.count else { throw Failure.invalidNpy("Truncated NPY header") }
        let hdr = String(decoding: data[hdrStart..<payloadStart], as: UTF8.self)

        // Extract 'descr': '...'
        guard let descrKey = hdr.range(of: "'descr'") ?? hdr.range(of: "\"descr\""),
              let colon = hdr[descrKey.upperBound...].firstIndex(of: ":") else {
            throw Failure.invalidNpy("Missing descr in NPY header")
        }
        let afterColon = hdr[hdr.index(after: colon)...].drop(while: { $0 == " " })
        guard let quote = afterColon.first, (quote == "'" || quote == "\"") else {
            throw Failure.invalidNpy("Malformed descr quote")
        }
        let dtypeStart = afterColon.index(after: afterColon.startIndex)
        guard let dtypeEnd = afterColon[dtypeStart...].firstIndex(of: quote) else {
            throw Failure.invalidNpy("Unterminated descr")
        }
        let dtype = String(afterColon[dtypeStart..<dtypeEnd])

        // Extract 'shape': (...)
        guard let shapeKey = hdr.range(of: "'shape'") ?? hdr.range(of: "\"shape\""),
              let openP = hdr[shapeKey.upperBound...].firstIndex(of: "("),
              let closeP = hdr[openP...].firstIndex(of: ")") else {
            throw Failure.invalidNpy("Missing shape in NPY header")
        }
        let inside = hdr[hdr.index(after: openP)..<closeP]
        let shape = inside.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }

        return NPYArray(dtype: dtype, shape: shape, payload: data.subdata(in: payloadStart..<data.count))
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func readFloat32LE(_ data: Data, at offset: Int) -> Float {
        Float(bitPattern: readUInt32LE(data, at: offset))
    }

    private static func readFloat64LE(_ data: Data, at offset: Int) -> Double {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return Double(bitPattern: lo | (hi << 32))
    }

    private static func halfToFloat(_ h: UInt16) -> Float {
        let sign = UInt32(h & 0x8000) << 16
        let exp = Int((h >> 10) & 0x1f)
        let mant = UInt32(h & 0x03ff)
        if exp == 0 {
            if mant == 0 { return Float(bitPattern: sign) }
            // Subnormal
            var m = mant
            var e = -14
            while (m & 0x0400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x03ff
            let bits = sign | UInt32(e + 127) << 23 | (m << 13)
            return Float(bitPattern: bits)
        }
        if exp == 31 {
            let bits = sign | 0x7f80_0000 | (mant << 13)
            return Float(bitPattern: bits)
        }
        let bits = sign | UInt32(exp - 15 + 127) << 23 | (mant << 13)
        return Float(bitPattern: bits)
    }

    private static func measureRateAndJitter(timestamps: [Double]) -> (fps: Double, jitterMs: Double) {
        guard timestamps.count >= 2 else { return (0, 0) }
        var dts: [Double] = []
        dts.reserveCapacity(timestamps.count - 1)
        for i in 1..<timestamps.count {
            let dt = timestamps[i] - timestamps[i - 1]
            if dt.isFinite, dt > 0 { dts.append(dt) }
        }
        guard !dts.isEmpty else { return (0, 0) }
        let meanDT = dts.reduce(0, +) / Double(dts.count)
        let fps = meanDT > 1e-6 ? (1.0 / meanDT) : 0
        var varSum = 0.0
        for dt in dts {
            let d = dt - meanDT
            varSum += d * d
        }
        let jitterMs = sqrt(varSum / Double(dts.count)) * 1000.0
        return (fps, jitterMs)
    }

    private static func cutBrightness(_ pixels: [UInt8], offset: Int) -> (mean: Double, std: Double) {
        let n = Int(ORE_MOUTH_CUT_PIXELS)
        guard offset + n <= pixels.count else { return (0, 0) }
        var sum = 0.0
        var sumSq = 0.0
        for i in offset..<(offset + n) {
            let v = Double(pixels[i])
            sum += v
            sumSq += v * v
        }
        let mu = sum / Double(n)
        let sd = sqrt(max(0.0, sumSq / Double(n) - mu * mu))
        return (mu, sd)
    }

    private static func darkMouthCentroid88(_ pixels: [UInt8], mean: Double, std: Double) -> (x: Double, y: Double)? {
        guard pixels.count >= Int(ORE_MOUTH_CUT_PIXELS) else { return nil }
        let thresh = std * 0.5
        var wsum = 0.0
        var wx = 0.0
        var wy = 0.0
        for r in 20..<68 {
            let row = r * 88
            for c in 16..<72 {
                let d = mean - Double(pixels[row + c])
                if d > thresh {
                    wsum += d
                    wx += d * Double(c)
                    wy += d * Double(r)
                }
            }
        }
        guard wsum > 1e-3 else { return nil }
        return (wx / wsum, wy / wsum)
    }

    private static func medianOrNil(_ vals: [Double]) -> Double? {
        guard !vals.isEmpty else { return nil }
        let s = vals.sorted()
        let m = s.count / 2
        return (s.count & 1) == 1 ? s[m] : 0.5 * (s[m - 1] + s[m])
    }

    private static func meanOrNil(_ vals: [Double]) -> Double? {
        guard !vals.isEmpty else { return nil }
        return vals.reduce(0, +) / Double(vals.count)
    }

    private static func roundTo(_ v: Double, places: Int) -> Double {
        guard v.isFinite else { return 0 }
        let f = pow(10.0, Double(places))
        return (v * f).rounded() / f
    }
}

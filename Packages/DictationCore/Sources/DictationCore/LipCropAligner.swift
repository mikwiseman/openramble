import Foundation

/// Places compact `LipCutFrame`s onto a non-overlapping 25 Hz clock-time grid.
///
/// Design invariants (REVIEW-1 #6 and #8, plus `REVIEW-of-LipCameraCapture` #3):
/// - Operates only on compact `96 x 96` cuts (`<= 18,432` bytes per seen frame,
///   `< 0.5 MB/s` at 25 fps). Raw camera frames are never buffered here.
/// - Single-assignment half-open clock bins `[t_k - 0.5/fps, t_k + 0.5/fps)`:
///   each camera picture fills at most one 40 ms slot (never duplicated onto an
///   adjacent slot on low-fps cameras or dropped frames).
/// - Every slot without a detected face stays strictly `faceSeen[k] == false`
///   with zeroed crop pixels — never a frozen copy of an earlier or later face.
public enum LipCropAligner {
    public static func align(
        cuts: [LipCutFrame],
        windowStart: Double,
        windowEnd: Double,
        fps: Double = LipCropSequence.targetFPS
    ) -> LipCropSequence? {
        guard windowStart.isFinite,
              windowEnd.isFinite,
              fps > 0,
              windowEnd > windowStart else {
            return nil
        }

        let duration = windowEnd - windowStart
        let rawCount = Int(floor(duration * fps))
        let frameCount = min(rawCount, LipCropSequence.maxFrames)
        guard frameCount > 0 else { return nil }

        let pixels = LipCropSequence.pixelsPerFrame
        var lip = [UInt8](repeating: 0, count: frameCount * pixels)
        var face = [UInt8](repeating: 0, count: frameCount * pixels)
        var faceSeen = [Bool](repeating: false, count: frameCount)
        var bestDistance = [Double](repeating: .infinity, count: frameCount)
        let halfPeriod = 0.5 / fps

        for cut in cuts where cut.isValid {
            let rel = (cut.timestampSeconds - windowStart) * fps
            let slot = Int(floor(rel + 0.5))
            guard slot >= 0, slot < frameCount else { continue }
            let slotTime = windowStart + Double(slot) / fps
            let distance = abs(cut.timestampSeconds - slotTime)
            guard distance < halfPeriod + 1e-12, distance < bestDistance[slot] else { continue }

            bestDistance[slot] = distance
            let offset = slot * pixels
            if cut.faceSeen {
                lip.replaceSubrange(offset..<(offset + pixels), with: cut.lip)
                face.replaceSubrange(offset..<(offset + pixels), with: cut.face)
                faceSeen[slot] = true
            } else {
                // Closer frame had no face: clear the slot rather than freezing a face.
                lip.replaceSubrange(offset..<(offset + pixels), with: repeatElement(UInt8(0), count: pixels))
                face.replaceSubrange(offset..<(offset + pixels), with: repeatElement(UInt8(0), count: pixels))
                faceSeen[slot] = false
            }
        }

        guard faceSeen.contains(true) else { return nil }
        return LipCropSequence(
            frameCount: frameCount,
            lip: lip,
            face: face,
            faceSeen: faceSeen,
            firstFrameTimestamp: windowStart
        )
    }
}

/// Default `LipCropFinding` backed by `LipCropAligner`.
public struct GridLipCropFinder: LipCropFinding {
    public init() {}

    public func alignCrops(
        from snapshot: LipCutTakeSnapshot,
        windowStart: Double,
        windowEnd: Double
    ) -> LipCropSequence? {
        LipCropAligner.align(
            cuts: snapshot.cuts,
            windowStart: windowStart,
            windowEnd: windowEnd
        )
    }
}

/// Online cut collector that processes raw camera pictures one by one, drops
/// each raw picture immediately, enforces the ~25 fps rate cap (`< 0.5 MB/s`),
/// and bounds total buffered cuts in memory.
public final class LipStreamingCutCollector: @unchecked Sendable {
    /// Minimum spacing between accepted frames (`0.028 s` = ~35.7 fps cap).
    /// Keeps 24/25/29.97/30 fps webcams intact (~5 ms jitter headroom below
    /// 33.3 ms — never halving 30 fps to 15 fps) while throttling 50/60/120 fps
    /// cameras to 25–30 fps so 25 Hz single-assignment slots stay 96–100% full
    /// and compact 96 x 96 cuts stay ~0.55 MB/s (50x smaller than raw 720p).
    public static let minimumFrameIntervalSeconds: Double = 0.028
    /// Hard safety ceiling matching the 5-minute in-memory audio cap
    /// (`300 s * 25 fps = 7,500` frames, `~138 MB` max).
    public static let defaultMaxBufferedCuts: Int = 7_500

    private let cutter: any LipFrameCutting
    private let minimumIntervalSeconds: Double
    private let maxBufferedCuts: Int
    private let lock = NSLock()
    private var cuts: [LipCutFrame] = []
    private var lastTimestamp: Double?

    public init(
        cutter: any LipFrameCutting,
        minimumIntervalSeconds: Double = LipStreamingCutCollector.minimumFrameIntervalSeconds,
        maxBufferedCuts: Int = LipStreamingCutCollector.defaultMaxBufferedCuts
    ) {
        self.cutter = cutter
        self.minimumIntervalSeconds = minimumIntervalSeconds
        self.maxBufferedCuts = max(1, maxBufferedCuts)
    }

    /// Processes a single raw frame and immediately discards it, keeping only
    /// the compact `96 x 96` cut (or an empty unseen marker).
    @discardableResult
    public func ingest(_ frame: LipCameraFrame) -> LipCutFrame? {
        guard frame.isValid else { return nil }
        let accepted: Bool = lock.withLock {
            if cuts.count >= maxBufferedCuts { return false }
            if let last = lastTimestamp, frame.timestampSeconds - last < minimumIntervalSeconds {
                return false
            }
            lastTimestamp = frame.timestampSeconds
            return true
        }
        guard accepted else { return nil }

        // Run cutter outside lock; `frame` is never stored past this call.
        let cut = cutter.cut(frame: frame)
        guard cut.isValid else { return nil }

        lock.withLock {
            if cuts.count < maxBufferedCuts {
                cuts.append(cut)
            }
        }
        return cut
    }

    public var totalPixelBytes: Int {
        lock.withLock { cuts.reduce(0) { $0 + $1.byteCount } }
    }

    public var count: Int {
        lock.withLock { cuts.count }
    }

    /// Extracts all compact cuts and immediately clears internal storage.
    public func drainSnapshot(
        cameraUID: String? = nil,
        audioStartTimestamp: Double,
        audioEndTimestamp: Double
    ) -> LipCutTakeSnapshot {
        let taken: [LipCutFrame] = lock.withLock {
            let result = cuts
            cuts = []
            lastTimestamp = nil
            return result
        }
        return LipCutTakeSnapshot(
            cameraUID: cameraUID,
            audioStartTimestamp: audioStartTimestamp,
            audioEndTimestamp: audioEndTimestamp,
            cuts: taken
        )
    }

    /// Drops every buffered cut from memory immediately.
    public func discardAll() {
        lock.withLock {
            cuts = []
            lastTimestamp = nil
        }
    }
}

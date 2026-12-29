import Foundation

/// The one clock, 25 pictures a second, that a take's pictures are put on.
///
/// The running take and the finished take use the same one, started at the
/// key-down. So what the reader saw while the key was held is exactly what the
/// plan for the finished take counts on, picture by picture.
public struct LipPictureGrid: Sendable, Equatable {
    public let start: Double
    public let fps: Double

    public init(start: Double, fps: Double = LipCropSequence.targetFPS) {
        self.start = start
        self.fps = fps
    }

    /// The nearest slot. Nil for a time that is none or lies hours away.
    public func slot(at time: Double) -> Int? {
        guard fps > 0 else { return nil }
        let lower = ((time - start) * fps).rounded(.down)
        // Compare on the camera's clock. Subtracting a large start can put
        // successive half-slot ties on opposite sides of the midpoint.
        // Allow one representable step for adding the delay and frame time
        // separately. A tie belongs to the later half-open bin.
        let midpoint = start + (lower + 0.5) / fps
        let slot = time >= midpoint.nextDown ? lower + 1 : lower
        return abs(slot) < 1e9 ? Int(slot) : nil
    }

    public func time(of slot: Int) -> Double { start + Double(slot) / fps }

    /// How many slots a picture may stand in for. A camera that has too little light
    /// slows down, and what it leaves out would come to the reader as a black picture.
    /// Two carry a camera with 7 pictures a second, and nobody says a sound in less.
    public static let longestStandIn = 2

    /// Which picture stands in for a slot that the camera left out after `last`, which shows
    /// the face: the nearer one of that and the `next`, and of two equally near ones the first.
    /// Nil where both are far. Before its first picture the camera left nothing out.
    public static func standIn(for slot: Int, after last: Int, before next: Int?) -> Int? {
        let nearest = next.map { $0 - slot < slot - last ? $0 : last } ?? last
        return abs(nearest - slot) <= longestStandIn ? nearest : nil
    }

    /// How far a time lies from the middle of its slot. Of two pictures in one
    /// slot the nearer one stays, and of two equally near ones the first.
    public func distance(of time: Double, from slot: Int) -> Double { abs(time - self.time(of: slot)) }
}

/// Places compact `LipCutFrame`s onto a non-overlapping 25 Hz clock-time grid.
///
/// Design invariants (REVIEW-1 #6 and #8, plus `REVIEW-of-LipCameraCapture` #3):
/// - Operates only on compact `96 x 96` cuts (`<= 18,432` bytes per seen frame,
///   `< 0.5 MB/s` at 25 fps). Raw camera frames are never buffered here.
/// - Single-assignment half-open clock bins `[t_k - 0.5/fps, t_k + 0.5/fps)`:
///   each camera picture is the first choice of one 40 ms slot only.
/// - Every slot whose picture shows no face stays strictly `faceSeen[k] == false`
///   with zeroed crop pixels — never a frozen copy of an earlier or later face.
/// - A slot that the camera left out takes the nearest picture (`standIn`): with black
///   pictures between them the lips of a camera with 15 a second were read far worse
///   (`research/lip-team-2026-12`, "Slow cameras").
/// - The window begins and ends at the nearest slot of the grid that started at
///   `gridStart`, at most 20 ms away. Without one the grid starts with the window.
public enum LipCropAligner {
    public static func align(
        cuts: [LipCutFrame],
        windowStart: Double,
        windowEnd: Double,
        gridStart: Double? = nil,
        fps: Double = LipCropSequence.targetFPS,
        cameraClockOffset: Double = 0
    ) -> LipCropSequence? {
        let grid = LipPictureGrid(start: gridStart ?? windowStart, fps: fps)
        let offset = cameraClockOffset.isFinite ? cameraClockOffset : 0
        guard fps > 0,
              let first = grid.slot(at: windowStart),
              let end = grid.slot(at: windowEnd) else {
            return nil
        }

        let frameCount = min(end - first, LipCropSequence.maxFrames)
        guard frameCount > 0 else { return nil }

        let pixels = LipCropSequence.pixelsPerFrame
        var lip = [UInt8](repeating: 0, count: frameCount * pixels)
        var face = [UInt8](repeating: 0, count: frameCount * pixels)
        var faceSeen = [Bool](repeating: false, count: frameCount)
        var mouthPoints = [LipMouthPoints?](repeating: nil, count: frameCount)
        var anyMouthPoints = false
        var bestDistance = [Double](repeating: .infinity, count: frameCount)

        for cut in cuts where cut.isValid {
            let alignedTime = cut.timestampSeconds + offset
            guard let place = grid.slot(at: alignedTime), (first..<end).contains(place) else { continue }
            let slot = place - first
            let distance = grid.distance(of: alignedTime, from: place)
            guard slot < frameCount, distance < bestDistance[slot] else { continue }

            bestDistance[slot] = distance
            let offset = slot * pixels
            if cut.hasReaderCrops {
                lip.replaceSubrange(offset..<(offset + pixels), with: cut.lip)
                face.replaceSubrange(offset..<(offset + pixels), with: cut.face)
                faceSeen[slot] = true
                mouthPoints[slot] = cut.mouthPoints
                if cut.mouthPoints != nil { anyMouthPoints = true }
            } else {
                // Closer frame had no face: clear the slot rather than freezing a face.
                lip.replaceSubrange(offset..<(offset + pixels), with: repeatElement(UInt8(0), count: pixels))
                face.replaceSubrange(offset..<(offset + pixels), with: repeatElement(UInt8(0), count: pixels))
                faceSeen[slot] = false
                mouthPoints[slot] = nil
            }
        }

        guard faceSeen.contains(true) else { return nil }
        let given = (0..<frameCount).filter { bestDistance[$0].isFinite }
        for (index, last) in given.enumerated() where faceSeen[last] {
            let next = index + 1 < given.count ? given[index + 1] : nil
            for slot in (last + 1)..<(next ?? frameCount) {
                guard let other = LipPictureGrid.standIn(for: slot, after: last, before: next), faceSeen[other] else { continue }
                let from = (other * pixels)..<((other + 1) * pixels), to = (slot * pixels)..<((slot + 1) * pixels)
                lip.replaceSubrange(to, with: Array(lip[from]))
                face.replaceSubrange(to, with: Array(face[from]))
                faceSeen[slot] = true
            }
        }
        return LipCropSequence(
            frameCount: frameCount,
            lip: lip,
            face: face,
            faceSeen: faceSeen,
            firstFrameTimestamp: grid.time(of: first),
            mouthPoints: anyMouthPoints ? mouthPoints : nil
        )
    }
}

/// Default `LipCropFinding` backed by `LipCropAligner`.
public struct GridLipCropFinder: LipCropFinding {
    public let cameraClockOffset: Double

    public init(cameraClockOffset: Double = 0) {
        self.cameraClockOffset = cameraClockOffset.isFinite ? cameraClockOffset : 0
    }

    public func alignCrops(
        from snapshot: LipCutTakeSnapshot,
        windowStart: Double,
        windowEnd: Double
    ) -> LipCropSequence? {
        LipCropAligner.align(
            cuts: snapshot.cuts,
            windowStart: windowStart,
            windowEnd: windowEnd,
            gridStart: snapshot.audioStartTimestamp,
            cameraClockOffset: cameraClockOffset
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

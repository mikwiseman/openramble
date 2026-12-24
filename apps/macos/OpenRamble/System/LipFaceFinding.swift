import CoreVideo
import DictationCore
import Foundation

/// Extracts mouth geometry (`opening`, `width`) and an upright, unmirrored
/// 18x14 greyscale mouth crop for the largest face in a camera pixel buffer.
///
/// Backed by the proven `VisionFaceFinder` + `MouthMatcherCutter` in
/// `VisionFaceCuts.swift` (one shared copy with the offline Job 2 proof).
/// Returning `nil` marks the frame `.unseen`. The camera capture calls this
/// synchronously on its background serial queue as frames arrive; frames that
/// are not ready when dictation ends are discarded without blocking.
public protocol LipFaceFinding: Sendable {
    /// Extracts one `LipPicture` (`seen == true`, `mouthPixels.count == 252`)
    /// from an upright, unmirrored BGRA pixel buffer, or `nil` when no face
    /// is found. Must never write to disk or retain the pixel buffer.
    func findLips(in pixelBuffer: CVPixelBuffer) -> LipPicture?
    /// Clears any per-take causal smoothing state between dictations.
    func resetTake()
}

public extension LipFaceFinding {
    func resetTake() {}
}

extension MouthMatcherFrame {
    /// Converts the proven 18x14 greyscale mouth cut and normalized mouth
    /// geometry into `DictationCore.LipPicture`.
    public var lipPicture: LipPicture? {
        guard mouth18x14.pixels.count == LipVoiceWeights.mouthPixelCount else {
            return nil
        }
        return LipPicture(
            seen: true,
            opening: opening,
            width: width,
            mouthPixels: mouth18x14.pixels
        )
    }
}

extension VisionFaceFinder: LipFaceFinding {
    public func findLips(in pixelBuffer: CVPixelBuffer) -> LipPicture? {
        guard let frame = try? processPixelBuffer(
            pixelBuffer,
            orientation: .up,
            timestampSeconds: 0,
            includeReaderCuts: false
        ) else {
            return nil
        }
        return frame.mouth18x14?.lipPicture
    }
}

/// Live per-take causal wrapper over `VisionFaceFinder` + `MouthMatcherCutter`.
///
/// Stateless `cutSingleFrame(overrideRatio: nil)` computes
/// `r = 2.13 * mouthWidth / faceWidth`, cancelling `faceWidth` whenever
/// unclamped so the 18x14 crop zooms in on rounded vowels and out on wide
/// vowels. This wrapper keeps tiny per-take scalar histories (running median
/// `r` up to 250 frames, 7-frame causal `faceWidth` median matching the 6-frame
/// left lookback of offline's centered 13-frame median, and 2-frame causal
/// `mouthCenter` mean with 0.5-frame lag) with immediate reset on large face
/// jumps (`> 0.5 * faceWidth`) and between takes (`resetTake()`). Zero pixels
/// are retained, and `VisionFaceCuts.swift` stays untouched.
public final class LiveVisionFaceFinder: LipFaceFinding, @unchecked Sendable {
    private static let maxRatioHistory = 250
    private static let causalFaceWidthWindow = 7
    private static let causalMouthCenterWindow = 2

    private struct History {
        var ratios: [Double] = []
        var faceWidths: [Double] = []
        var mouthCenters: [Point2D] = []
        var lastCenter: Point2D?
    }

    private let finder: VisionFaceFinder
    private let cutter: MouthMatcherCutter
    private let lock = NSLock()
    private var history = History()

    public init(
        finder: VisionFaceFinder = VisionFaceFinder(),
        cutter: MouthMatcherCutter = MouthMatcherCutter()
    ) {
        self.finder = finder
        self.cutter = cutter
    }

    public func resetTake() {
        lock.withLock { history = History() }
    }

    public func findLips(in pixelBuffer: CVPixelBuffer) -> LipPicture? {
        guard let detection = try? finder.detectPrimary(in: pixelBuffer, orientation: .up),
              let gray = GrayImage.fromPixelBuffer(pixelBuffer, orientation: .up) else {
            return nil
        }
        return cutFrame(frame: gray, detection: detection).lipPicture
    }

    func cutFrame(frame: GrayImage, detection d: FaceDetection) -> MouthMatcherFrame {
        let (r, smoothW, center): (Double, Double, Point2D) = lock.withLock {
            if let prev = history.lastCenter,
               d.mouthCenter.distance(to: prev) > max(d.faceWidth * 0.5, 1.0) {
                history.faceWidths.removeAll(keepingCapacity: true)
                history.mouthCenters.removeAll(keepingCapacity: true)
            }
            history.lastCenter = d.mouthCenter

            let rawRatio = cutter.ratioScale * d.mouthWidthPixels / max(d.faceWidth, 1e-6)
            history.ratios.append(rawRatio)
            if history.ratios.count > Self.maxRatioHistory {
                history.ratios.removeFirst()
            }
            history.faceWidths.append(d.faceWidth)
            if history.faceWidths.count > Self.causalFaceWidthWindow {
                history.faceWidths.removeFirst()
            }
            history.mouthCenters.append(d.mouthCenter)
            if history.mouthCenters.count > Self.causalMouthCenterWindow {
                history.mouthCenters.removeFirst()
            }

            let medRatio = min(max(TemporalFilter.median(history.ratios), cutter.minRatio), cutter.maxRatio)
            let medWidth = TemporalFilter.median(history.faceWidths)
            let invCount = 1.0 / Double(history.mouthCenters.count)
            var sx = 0.0
            var sy = 0.0
            for p in history.mouthCenters {
                sx += p.x
                sy += p.y
            }
            return (medRatio, medWidth, Point2D(x: sx * invCount, y: sy * invCount))
        }

        let h = max(smoothW * r * 0.5, 1.0)
        let xLeft = center.x - 0.75 * h
        let xRight = center.x + 0.75 * h
        let yTop = center.y - 0.50 * h
        let yBottom = center.y + (2.0 / 3.0) * h
        let sub72x56 = ImageSampler.cropAxisAligned(
            frame,
            left: xLeft,
            top: yTop,
            right: xRight,
            bottom: yBottom,
            outWidth: 72,
            outHeight: 56,
            borderValue: cutter.borderValue
        )
        let mouth18x14 = ImageSampler.downsample4x4(sub72x56)
        return MouthMatcherFrame(
            opening: Float(d.normalizedOpening),
            width: Float(d.normalizedWidth),
            mouth18x14: mouth18x14,
            sourceBox: Rect2D(x: xLeft, y: yTop, width: xRight - xLeft, height: yBottom - yTop)
        )
    }
}

/// Snapshot of pictures already processed during one dictation take, together
/// with the active camera's stable device UID for delay calibration.
public struct LipCameraTakeSnapshot: Sendable, Equatable {
    public let cameraUID: String?
    public let pictures: [TimedLipPicture]

    public static let empty = LipCameraTakeSnapshot(cameraUID: nil, pictures: [])

    public init(cameraUID: String?, pictures: [TimedLipPicture]) {
        self.cameraUID = cameraUID
        self.pictures = pictures
    }
}

/// Pictures of takes that ended and are still being recognized. Two can overlap,
/// and a take without words never asks for its own, so a take gets the pictures
/// that were made while it was heard, not simply the oldest ones.
struct LipTakeQueue {
    private var takes: [LipCameraTakeSnapshot] = []

    mutating func add(_ take: LipCameraTakeSnapshot) {
        if !take.pictures.isEmpty { takes.append(take) }
    }

    mutating func take(
        from start: ContinuousClock.Instant, to end: ContinuousClock.Instant
    ) -> LipCameraTakeSnapshot? {
        while let next = takes.first, let first = next.pictures.first, let last = next.pictures.last {
            guard first.capturedAt < end else { return nil }
            takes.removeFirst()
            if last.capturedAt > start { return next }
        }
        return nil
    }
}

/// Non-blocking camera seam for dictation lip matching.
public protocol LipCameraCapturing: Sendable {
    /// Begins capturing frames for `session` asynchronously. Never prompts for
    /// permission, never writes to disk, and never delays dictation.
    func start(session: DictationSessionID)
    /// Immediately stops capture for `session` and returns only the pictures
    /// already finished (no waiting for in-flight face detection).
    func finish(session: DictationSessionID) -> LipCameraTakeSnapshot
    /// Abandons `session` and drops any buffered pictures from memory.
    func cancel(session: DictationSessionID)
}

/// Safe no-op camera double for release builds and audio-only tests.
public struct NoOpLipCameraCapture: LipCameraCapturing {
    public init() {}
    public func start(session: DictationSessionID) {}
    public func finish(session: DictationSessionID) -> LipCameraTakeSnapshot { .empty }
    public func cancel(session: DictationSessionID) {}
}

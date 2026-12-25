import CoreVideo
import DictationCore
import Foundation

/// Extracts mouth geometry (`opening`, `width`) and an upright, unmirrored
/// 18x14 greyscale mouth crop for the largest face in a camera pixel buffer.
///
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

/// Finds the mouth in one picture after the other, with a steady cut.
///
/// Cut by itself, every picture would zoom in on a round vowel and out on a wide
/// one. So the cut's size and place come from the pictures before: the median of
/// the mouth's share of the face, of the last seven face widths, and the mean of
/// the last two places. A face that jumps starts anew, and so does each take.
/// Only these numbers are kept, no picture.
public final class LiveVisionFaceFinder: LipFaceFinding, @unchecked Sendable {
    private static let maxRatioHistory = 250
    private static let causalFaceWidthWindow = 7
    private static let causalMouthCenterWindow = 2

    private struct History {
        var ratios: [Double] = []
        var faceWidths: [Double] = []
        var mouthCenters: [Point2D] = []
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
        guard let detection = try? finder.detectPrimary(in: pixelBuffer),
              let gray = GrayImage.fromPixelBuffer(pixelBuffer) else {
            return nil
        }
        return cutFrame(frame: gray, detection: detection).lipPicture
    }

    func cutFrame(frame: GrayImage, detection d: FaceDetection) -> MouthMatcherFrame {
        let (ratio, faceWidth, center): (Double, Double, Point2D) = lock.withLock {
            if let last = history.mouthCenters.last,
               d.mouthCenter.distance(to: last) > max(d.faceWidth * 0.5, 1.0) {
                history.faceWidths.removeAll(keepingCapacity: true)
                history.mouthCenters.removeAll(keepingCapacity: true)
            }
            func keep<Value>(_ value: Value, in list: inout [Value], atMost count: Int) {
                list.append(value)
                if list.count > count { list.removeFirst() }
            }
            keep(MouthMatcherCutter.ratio(d), in: &history.ratios, atMost: Self.maxRatioHistory)
            keep(d.faceWidth, in: &history.faceWidths, atMost: Self.causalFaceWidthWindow)
            keep(d.mouthCenter, in: &history.mouthCenters, atMost: Self.causalMouthCenterWindow)
            let sum = history.mouthCenters.reduce(Point2D(x: 0, y: 0), +)
            return (
                TemporalFilter.median(history.ratios),
                TemporalFilter.median(history.faceWidths),
                sum * (1.0 / Double(history.mouthCenters.count))
            )
        }
        return cutter.cutSingleFrame(frame: frame, detection: d, faceWidth: faceWidth, center: center, ratio: ratio)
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

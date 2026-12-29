@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import DictationCore
import Foundation
import LocalASR

/// Extracts compact `96 x 96` upright greyscale lip and face cuts from a single
/// live camera `CVPixelBuffer`, dropping the raw pixel buffer immediately.
///
/// Backed by the proven `VisionFaceFinder` + `LipReaderCutter` in
/// `VisionFaceCuts.swift` (one shared copy with the offline proof and neighbour
/// branch). Called synchronously on `LipCameraCapture`'s dedicated background
/// serial queue as frames arrive. Must never write to disk, log pictures/scores,
/// or retain the `CVPixelBuffer` past the call.
public protocol LipPixelBufferCutting: Sendable {
    func cutLips(in pixelBuffer: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame
    /// Clears any per-take causal smoothing state between dictations.
    func resetTake()
}

public extension LipPixelBufferCutting {
    func resetTake() {}
}

private extension FaceDetection {
    var observation: EyesFaceObservation {
        EyesFaceObservation(faceCount: 1, centerX: mouthCenter.x, centerY: mouthCenter.y, size: faceWidth)
    }
}

extension VisionFaceFinder: LipPixelBufferCutting {
    public func cutLips(in pixelBuffer: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame {
        VisionLipPixelBufferCutter(finder: self).cutLips(in: pixelBuffer, timestampSeconds: timestampSeconds)
    }

    fileprivate func cutSingleFace(
        in image: CVPixelBuffer, at time: Double, cut: (GrayImage, FaceDetection, Double) -> LipCutFrame
    ) -> LipCutFrame {
        guard let found = try? faces(in: image, orientation: .up) else { return .unseen(at: time) }
        let count = found.widths.count
        guard let face = Self.selectPrimaryFace(from: found.detections),
              let gray = GrayImage.fromPixelBuffer(image, orientation: .up) else {
            return .unseen(at: time, faceObservation: count > 1 ? .init(faceCount: count, centerX: 0, centerY: 0, size: 0) : nil)
        }
        let seen = cut(gray, face, time)
        guard count > 1 else { return seen }
        // Whether the largest one is the person's, the whole film decides (`LipFilm`).
        return LipCutFrame(
            timestampSeconds: seen.timestampSeconds, lip: seen.lip, face: seen.face, faceSeen: seen.faceSeen,
            mouthPoints: seen.mouthPoints, faceObservation: EyesFaceObservation(
                faceCount: count, centerX: face.mouthCenter.x, centerY: face.mouthCenter.y, size: face.faceWidth,
                nextSize: Self.nextSize(beside: face, widths: found.widths)
            )
        )
    }
}

/// Live per-take wrapper over `VisionFaceFinder`, `LipReaderCutter`, and
/// `MouthMatcherCutter` (repaired for REVIEW-2-of-LipCameraCapture Fault 3).
///
/// Guarantees:
/// - **Lip reader (`96 x 96` lip + face cuts matching `files/scripts/crops.py`):**
///   maintains a bounded causal window of up to `smoothingWindow` (`12`) 4-point
///   anchor quads (`<= 768` bytes, zero pixel buffers retained), applies the
///   exact translation-preserving anchor average (`curMean - smMean` shift from
///   `flcrops.py::_smoothed`), resets on large face jumps (`> 0.5 * faceWidth`)
///   and between takes via `resetTake()`, and feeds the smoothed anchors through
///   the untouched `LipReaderCutter` pipeline (`256 x 256` LMeDS similarity warp,
///   `96 x 96` mouth slice, `96 x 96` `INTER_AREA` face downsample; `ore_lips`
///   center-crops `[4..<92]` to `88 x 88`).
/// - **Mouth matcher (`18 x 14` cut matching `other/repair-2-of-LipCameraCapture.patch`):**
///   exposes `cutMouthMatcher(frame:detection:)` with causal running-median ratio
///   (no phoneme zoom), 13-frame median `faceWidth`, 3-frame smoothed `mouthCenter`,
///   and jump/take reset so both branches share one `LiveVisionFaceFinder`.
public final class LiveVisionFaceFinder: LipPixelBufferCutting, @unchecked Sendable {
    private static let maxRatioHistory = 250

    private struct ReaderHistory {
        var anchors: [(timestamp: Double, points: [Point2D])] = []
        var lastCenter: Point2D?
    }

    private struct MouthHistory {
        var ratios: [(timestamp: Double, value: Double)] = []
        var faceWidths: [(timestamp: Double, value: Double)] = []
        var mouthCenters: [(timestamp: Double, point: Point2D)] = []
        var lastCenter: Point2D?
    }

    private let finder: VisionFaceFinder
    private let mouthCutter: MouthMatcherCutter
    private let readerCutter: LipReaderCutter
    private let lock = NSLock()
    private var readerHistory = ReaderHistory()
    private var mouthHistory = MouthHistory()

    public init(
        finder: VisionFaceFinder = VisionFaceFinder(),
        mouthCutter: MouthMatcherCutter = MouthMatcherCutter(),
        readerCutter: LipReaderCutter = LipReaderCutter()
    ) {
        self.finder = finder
        self.mouthCutter = mouthCutter
        self.readerCutter = readerCutter
    }

    public func resetTake() {
        lock.withLock {
            readerHistory = ReaderHistory()
            mouthHistory = MouthHistory()
        }
    }

    public func cutLips(in pixelBuffer: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame {
        finder.cutSingleFace(in: pixelBuffer, at: timestampSeconds, cut: cutReader)
    }

    /// Cuts the lip reader's `96 x 96` upright greyscale lip and face frames
    /// using causal translation-preserving anchor smoothing (`smoothingWindow = 12`)
    /// alongside the `18 x 14` mouth-matcher crop and normalized mouth points
    /// (`opening`, `width`) from the same Vision detection for `ore_sync`.
    func cutReader(frame: GrayImage, detection d: FaceDetection, timestampSeconds: Double) -> LipCutFrame {
        guard let cut = cutReaderFrame(frame: frame, detection: d, timestampSeconds: timestampSeconds) else {
            return .unseen(at: timestampSeconds)
        }
        let mouth = cutMouthMatcher(frame: frame, detection: d, timestampSeconds: timestampSeconds)
        let mouthPoints = LipMouthPoints(
            opening: mouth.opening,
            width: mouth.width,
            mouth18x14: mouth.mouth18x14.pixels
        )
        return LipCutFrame(
            timestampSeconds: timestampSeconds,
            lip: cut.lip.pixels,
            face: cut.face.pixels,
            faceSeen: true,
            mouthPoints: mouthPoints,
            faceObservation: d.observation
        )
    }

    func cutReaderFrame(
        frame: GrayImage,
        detection d: FaceDetection,
        timestampSeconds: Double = .nan
    ) -> LipReaderFrame? {
        let raw = d.readerAnchors
        let smoothed: [Point2D] = lock.withLock {
            if let prev = readerHistory.lastCenter,
               d.mouthCenter.distance(to: prev) > max(d.faceWidth * 0.5, 1.0) {
                readerHistory.anchors.removeAll(keepingCapacity: true)
            }
            readerHistory.lastCenter = d.mouthCenter
            let ts = timestampSeconds.isFinite
                ? timestampSeconds
                : ((readerHistory.anchors.last?.timestamp ?? -0.04) + 0.04)
            readerHistory.anchors.append((ts, raw))
            let limit = max(1, readerCutter.params.smoothingWindow)
            let windowSeconds = Double(limit) / 25.0
            let cutoff = ts - windowSeconds - 1e-6
            readerHistory.anchors.removeAll { $0.timestamp < cutoff }
            let hardCap = limit * 2
            if readerHistory.anchors.count > hardCap {
                readerHistory.anchors.removeFirst(readerHistory.anchors.count - hardCap)
            }
            return Self.causalTranslationPreservingAnchors(readerHistory.anchors.map(\.points))
        }
        return readerCutter.cut(optionalFrames: [frame], anchors: [smoothed]).frames.first
    }

    /// Cuts the `18 x 14` mouth-matcher frame using time-windowed causal median
    /// ratio (10 s), faceWidth (0.52 s), and mouthCenter (0.12 s) so 15/24/30 fps
    /// webcams share the exact same physical smoothing duration.
    func cutMouthMatcher(
        frame: GrayImage,
        detection d: FaceDetection,
        timestampSeconds: Double = .nan
    ) -> MouthMatcherFrame {
        let (r, smoothW, center): (Double, Double, Point2D) = lock.withLock {
            if let prev = mouthHistory.lastCenter,
               d.mouthCenter.distance(to: prev) > max(d.faceWidth * 0.5, 1.0) {
                mouthHistory.faceWidths.removeAll(keepingCapacity: true)
                mouthHistory.mouthCenters.removeAll(keepingCapacity: true)
            }
            mouthHistory.lastCenter = d.mouthCenter

            let ts = timestampSeconds.isFinite
                ? timestampSeconds
                : ((mouthHistory.faceWidths.last?.timestamp ?? -0.04) + 0.04)
            let rawRatio = mouthCutter.ratioScale * d.mouthWidthPixels / max(d.faceWidth, 1e-6)
            mouthHistory.ratios.append((ts, rawRatio))
            let ratioCutoff = ts - 10.0 - 1e-6
            mouthHistory.ratios.removeAll { $0.timestamp < ratioCutoff }
            if mouthHistory.ratios.count > Self.maxRatioHistory {
                mouthHistory.ratios.removeFirst(mouthHistory.ratios.count - Self.maxRatioHistory)
            }

            let fwWindowSec = Double(max(1, mouthCutter.faceWidthMedianWindow)) / 25.0
            mouthHistory.faceWidths.append((ts, d.faceWidth))
            mouthHistory.faceWidths.removeAll { $0.timestamp < ts - fwWindowSec - 1e-6 }
            if mouthHistory.faceWidths.count > mouthCutter.faceWidthMedianWindow * 2 {
                mouthHistory.faceWidths.removeFirst()
            }

            let mcWindowSec = Double(max(1, mouthCutter.mouthCenterSmoothWindow)) / 25.0
            mouthHistory.mouthCenters.append((ts, d.mouthCenter))
            mouthHistory.mouthCenters.removeAll { $0.timestamp < ts - mcWindowSec - 1e-6 }
            if mouthHistory.mouthCenters.count > mouthCutter.mouthCenterSmoothWindow * 2 {
                mouthHistory.mouthCenters.removeFirst()
            }

            let medRatio = min(max(TemporalFilter.median(mouthHistory.ratios.map(\.value)), mouthCutter.minRatio), mouthCutter.maxRatio)
            let medWidth = TemporalFilter.median(mouthHistory.faceWidths.map(\.value))
            let invCount = 1.0 / Double(mouthHistory.mouthCenters.count)
            var sx = 0.0
            var sy = 0.0
            for entry in mouthHistory.mouthCenters {
                sx += entry.point.x
                sy += entry.point.y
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
            borderValue: mouthCutter.borderValue
        )
        let mouth18x14 = ImageSampler.downsample4x4(sub72x56)
        return MouthMatcherFrame(
            opening: Float(d.normalizedOpening),
            width: Float(d.normalizedWidth),
            mouth18x14: mouth18x14,
            sourceBox: Rect2D(x: xLeft, y: yTop, width: xRight - xLeft, height: yBottom - yTop)
        )
    }

    /// Translation-preserving causal average of recent 4-point anchor quads,
    /// matching `flcrops.py::_smoothed` (`LipReaderCutter.smoothedAnchors`) with
    /// zero lag on head translation and `~sqrt(12)` jitter reduction on scale/roll.
    static func causalTranslationPreservingAnchors(_ history: [[Point2D]]) -> [Point2D] {
        guard let current = history.last, current.count == 4 else { return [] }
        let count = Double(history.count)
        var mean = [Point2D](repeating: Point2D(x: 0, y: 0), count: 4)
        for anchors in history {
            for k in 0..<4 {
                mean[k] = mean[k] + anchors[k]
            }
        }
        let inv = 1.0 / count
        for k in 0..<4 {
            mean[k] = mean[k] * inv
        }
        let curCentroid = current.reduce(Point2D(x: 0, y: 0), +) * 0.25
        let meanCentroid = mean.reduce(Point2D(x: 0, y: 0), +) * 0.25
        let shift = curCentroid - meanCentroid
        return mean.map { $0 + shift }
    }
}

/// Shared Apple Vision face/mouth cutter backed by `VisionFaceCuts.swift`
/// with an injectable `VisionFaceFinder` and `LipReaderCutter`.
/// One copy of the face finder, running once per camera frame.
public struct VisionLipPixelBufferCutter: LipPixelBufferCutting {
    private let finder: VisionFaceFinder
    private let readerCutter: LipReaderCutter

    public init(
        finder: VisionFaceFinder = VisionFaceFinder(),
        readerCutter: LipReaderCutter = LipReaderCutter()
    ) {
        self.finder = finder
        self.readerCutter = readerCutter
    }

    public func cutLips(in pixelBuffer: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame {
        finder.cutSingleFace(in: pixelBuffer, at: timestampSeconds) { gray, face, time in
            let cuts = readerCutter.cutSingleFrame(frame: gray, detection: face)
            return LipCutFrame(
                timestampSeconds: time, lip: cuts.lip.pixels, face: cuts.face.pixels,
                faceSeen: true, faceObservation: face.observation
            )
        }
    }
}

/// Thin seam matching `OreMouthFinder` (`LocalASR`).
///
/// Connects the C/NEON hybrid Vision + KLT mouth finder into the existing
/// `LipCameraCapture` — zero second camera path.
public protocol EyesMouthFinding: AnyObject {
    func findMouth88(
        in pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double
    ) -> (hasFace: Bool, cut88x88: [UInt8], observation: EyesFaceObservation?)
    func reset()
}

/// Connects `LocalASR.OreMouthFinder` (zero-copy Vision keyframe + C/NEON KLT
/// tracker in `repo/engine`) to `LipCameraCapture`'s `EyesMouthFinding` seam.
/// Allocates zero bytes when no face is seen and a single compact `7,744`-byte
/// `88 x 88` buffer when a face is seen, carrying face count, center, and size
/// into `EyesSteadyFaceGuard`.
public final class OreEyesMouthFinderAdapter: EyesMouthFinding, @unchecked Sendable {
    private let finder: OreMouthFinder
    private var scratch: [UInt8]

    public init(config: OreMouthFinderConfig = OreMouthFinderConfig()) {
        self.finder = OreMouthFinder(config: config)
        self.scratch = [UInt8](repeating: 0, count: LipCutFrame.eyesPixelsPerCrop)
    }

    public func findMouth88(
        in pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double
    ) -> (hasFace: Bool, cut88x88: [UInt8], observation: EyesFaceObservation?) {
        let meta = scratch.withUnsafeMutableBufferPointer { buf -> (hasFace: Bool, faceCount: Int, cx: Double, cy: Double, size: Double) in
            guard let base = buf.baseAddress else { return (false, 0, 0, 0, 0) }
            let res = finder.processZeroAlloc(
                pixelBuffer: pixelBuffer,
                outCut: base,
                timestampSeconds: timestampSeconds,
                orientation: .up
            )
            let boxSize = Double(res.pose.scale) * Double(LipCutFrame.eyesCropSize)
            return (res.hasFace, res.faceCount, Double(res.pose.cx), Double(res.pose.cy), boxSize)
        }
        let obs = EyesFaceObservation(
            faceCount: meta.faceCount,
            centerX: meta.cx,
            centerY: meta.cy,
            size: meta.size
        )
        guard meta.hasFace else { return (false, [], obs) }
        return (true, Array(scratch), obs)
    }

    public func reset() {
        finder.reset()
    }
}

/// Compact `88 x 88`-only `LipPixelBufferCutting` adapter backed by an
/// `EyesMouthFinding` (such as `OreEyesMouthFinderAdapter`). Produces `7,744`-byte cuts
/// (`193.6 KB/s` at 25 fps, zero raw frames retained) on `LipCameraCapture`'s
/// existing background camera queue.
public final class EyesMouthFinderCutter: LipPixelBufferCutting, @unchecked Sendable {
    private let finder: any EyesMouthFinding
    private let lock = NSLock()

    public init(finder: any EyesMouthFinding) {
        self.finder = finder
    }

    public func cutLips(in pixelBuffer: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame {
        let result = lock.withLock {
            finder.findMouth88(in: pixelBuffer, timestampSeconds: timestampSeconds)
        }
        guard result.hasFace, result.cut88x88.count == LipCutFrame.eyesPixelsPerCrop else {
            return .unseen(at: timestampSeconds, faceObservation: result.observation)
        }
        return LipCutFrame(
            timestampSeconds: timestampSeconds,
            mouth88: result.cut88x88,
            faceSeen: true,
            faceObservation: result.observation
        )
    }

    public func resetTake() {
        lock.withLock { finder.reset() }
    }
}

/// Placeholder cutter that marks every frame unseen without touching disk.
public struct UnavailableLipPixelBufferCutter: LipPixelBufferCutting {
    public init() {}

    public func cutLips(in pixelBuffer: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame {
        .unseen(at: timestampSeconds)
    }
}

/// Safe no-op camera double for release builds and audio-only tests.
public struct NoOpLipCameraCapture: LipCameraCapturing {
    public init() {}

    public func startCapture(
        session: DictationSessionID,
        audioStartTimestamp: Double
    ) async -> (any LipCameraTake)? {
        nil
    }

    public func cancelAll() {}
}

/// Thin backend seam for `LipCameraCapture` so session lifecycle
/// (authorization, start/stop, stale `finish`, `cancel`, `deinit`) can be
/// verified deterministically without touching camera hardware.
protocol LipCameraHardwareBackend: Sendable {
    /// Checked strictly on `LipCameraCapture`'s background queue (never on
    /// `@MainActor`). Must never trigger a camera permission prompt.
    func isAuthorized() -> Bool
    /// Starts capturing upright unmirrored frames and returns the camera UID
    /// plus a stop closure for that exact session, or `nil` on failure.
    /// - Parameter isWanted: Asked right before the camera would light up. Getting that far takes
    ///   macOS a while, and the key may be up again by then.
    func startSession(
        delegate: any AVCaptureVideoDataOutputSampleBufferDelegate,
        queue: DispatchQueue,
        isWanted: () -> Bool
    ) -> (cameraUID: String, stop: @Sendable () -> Void)?
}

private struct AVFoundationLipCameraBackend: LipCameraHardwareBackend {
    private struct SendableSession: @unchecked Sendable {
        let session: AVCaptureSession
        let output: AVCaptureVideoDataOutput
        // Keep the delegate alive until the output is disconnected on the camera queue.
        let delegate: any AVCaptureVideoDataOutputSampleBufferDelegate
    }

    func isAuthorized() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    func startSession(
        delegate: any AVCaptureVideoDataOutputSampleBufferDelegate,
        queue: DispatchQueue,
        isWanted: () -> Bool
    ) -> (cameraUID: String, stop: @Sendable () -> Void)? {
        guard let device = AVCaptureDevice.default(for: .video) else { return nil }

        let captureSession = AVCaptureSession()
        captureSession.beginConfiguration()
        if captureSession.canSetSessionPreset(.vga640x480) {
            captureSession.sessionPreset = .vga640x480
        } else if captureSession.canSetSessionPreset(.medium) {
            captureSession.sessionPreset = .medium
        }

        guard let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            return nil
        }
        captureSession.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(delegate, queue: queue)
        guard captureSession.canAddOutput(output) else {
            captureSession.commitConfiguration()
            return nil
        }
        captureSession.addOutput(output)

        // Upright, unmirrored.
        if let connection = output.connection(with: .video) {
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            if connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0
            }
        }
        captureSession.commitConfiguration()

        guard isWanted() else {
            output.setSampleBufferDelegate(nil, queue: nil)
            return nil
        }
        captureSession.startRunning()
        guard captureSession.isRunning else {
            output.setSampleBufferDelegate(nil, queue: nil)
            captureSession.stopRunning()
            return nil
        }
        let box = SendableSession(session: captureSession, output: output, delegate: delegate)
        return (
            cameraUID: device.uniqueID,
            stop: {
                box.output.setSampleBufferDelegate(nil, queue: nil)
                box.session.stopRunning()
            }
        )
    }
}

/// Thin AVFoundation camera capture for lip reading and "My lips".
///
/// One camera for the whole Mac app. Guarantees:
/// - Never prompts for camera permission and never performs synchronous TCC IPC
///   on `@MainActor` (authorization is checked on the background camera queue).
/// - Processes each raw picture as it arrives inside `autoreleasepool` into
///   compact `96 x 96` cuts (`< 0.5 MB/s` at 25 fps), immediately releasing the
///   `CVPixelBuffer` and never retaining raw frames or writing to disk/logs.
/// - Session-fenced: a late start, `finish` or `cancel` of take 1 never stops
///   take 2.
/// - Stops immediately on `finish`, `cancel`, `cancelAll` (screen lock, Mac
///   sleep, user switch, recording start, screen-recording camera),
///   `stopSynchronouslyForTermination` (app quit), and `deinit`.
public final class LipCameraCapture: NSObject, LipCameraCapturing, @unchecked Sendable {
    /// Selects how the single shared `LipCameraCapture` cuts frames for a take:
    /// - `.legacyLipReader`: `96 x 96` dual cuts retained in the finish snapshot.
    /// - `.eyesHints`: `88 x 88` mouth cuts via `OreMouthFinder` streamed live
    ///   with zero snapshot retention (flat memory across 20-minute takes).
    public enum CapturePurpose: Sendable, Equatable {
        case legacyLipReader
        case eyesHints
    }

    // Keeps 24/25/29.97/30 fps intact (~5 ms jitter headroom below 33.3 ms)
    // while throttling 50/60/120 fps cameras to 25-30 fps so 25 Hz slots stay full.
    private static let minimumFrameIntervalSeconds = LipStreamingCutCollector.minimumFrameIntervalSeconds
    private static let maxBufferedCuts = LipStreamingCutCollector.defaultMaxBufferedCuts

    private struct State {
        var activeSession: DictationSessionID?
        var cameraUID: String?
        var audioStartTimestamp: Double = 0
        var cuts: [LipCutFrame] = []
        var lastProcessedTimestamp: Double?
        var lastHardwareFrameSignature: [UInt8]?
        var continuation: AsyncStream<LipCutFrame>.Continuation?
    }

    private struct RunningSession {
        let sessionID: DictationSessionID
        let delegate: FrameDelegate
        let stop: @Sendable () -> Void
    }

    private final class ActiveTake: LipCameraTake, @unchecked Sendable {
        let sessionID: DictationSessionID
        let cuts: AsyncStream<LipCutFrame>
        private weak var owner: LipCameraCapture?

        init(
            sessionID: DictationSessionID,
            cuts: AsyncStream<LipCutFrame>,
            owner: LipCameraCapture
        ) {
            self.sessionID = sessionID
            self.cuts = cuts
            self.owner = owner
        }

        func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
            owner?.finish(session: sessionID, audioEndTimestamp: audioEndTimestamp) ?? .empty
        }

        func cancel() async {
            owner?.cancel(session: sessionID)
        }
    }

    private let legacyCutter: any LipPixelBufferCutting
    private var eyesCutter: (any LipPixelBufferCutting)?
    private var activeCutter: any LipPixelBufferCutting
    private var retainSnapshotCuts: Bool = true
    private let backend: any LipCameraHardwareBackend
    private let queue = DispatchQueue(label: "is.waiwai.openramble.lips-camera", qos: .userInitiated)
    private let lock = NSLock()
    private var state = State()
    private var newestSession: DictationSessionID?
    private var runningSession: RunningSession?

    public convenience init(cutter: any LipPixelBufferCutting = LiveVisionFaceFinder()) {
        self.init(cutter: cutter, backend: AVFoundationLipCameraBackend())
    }

    init(
        cutter: any LipPixelBufferCutting,
        backend: any LipCameraHardwareBackend
    ) {
        self.legacyCutter = cutter
        self.activeCutter = cutter
        self.backend = backend
        super.init()
    }

    /// Configures the single shared `LipCameraCapture` for either Eyes
    /// (`OreMouthFinder`, `88 x 88` streamed with zero snapshot retention) or
    /// legacy post-hoc lip reading (`96 x 96` retained in finish snapshot).
    /// Lazily creates `OreMouthFinder` only when Eyes actually opens the camera.
    public func prepare(for purpose: CapturePurpose) {
        lock.withLock {
            switch purpose {
            case .legacyLipReader:
                activeCutter = legacyCutter
                retainSnapshotCuts = true
            case .eyesHints:
                if eyesCutter == nil {
                    eyesCutter = EyesMouthFinderCutter(finder: OreEyesMouthFinderAdapter())
                }
                if let eyesCutter {
                    activeCutter = eyesCutter
                }
                retainSnapshotCuts = false
            }
        }
    }

    deinit {
        let (cont, stop): (AsyncStream<LipCutFrame>.Continuation?, (@Sendable () -> Void)?) = lock.withLock {
            let existingCont = state.continuation
            state = State()
            let existingStop = runningSession?.stop
            runningSession = nil
            return (existingCont, existingStop)
        }
        cont?.finish()
        if let stop {
            queue.async { stop() }
        }
    }

    // MARK: - LipCameraCapturing

    /// An iPhone says it is built in as well, so it is asked about by itself.
    public var isTheMacsOwn: Bool {
        guard let device = AVCaptureDevice.default(for: .video) else { return false }
        return device.deviceType == .builtInWideAngleCamera && !device.isContinuityCamera
    }

    public func startCapture(
        session sessionID: DictationSessionID,
        audioStartTimestamp: Double
    ) async -> (any LipCameraTake)? {
        let (stream, continuation) = AsyncStream.makeStream(of: LipCutFrame.self)
        let (isTurn, previous): (Bool, AsyncStream<LipCutFrame>.Continuation?) = lock.withLock {
            guard !Task.isCancelled else { return (false, nil) }
            if let newest = newestSession, sessionID < newest { return (false, nil) }
            newestSession = sessionID
            let old = state.continuation
            state = State(
                activeSession: sessionID,
                cameraUID: nil,
                audioStartTimestamp: audioStartTimestamp,
                cuts: [],
                lastProcessedTimestamp: nil,
                continuation: continuation
            )
            // Still under the lock: the camera gets the starts in the order of the
            // takes, so what one of them stops is always from before it.
            queue.async { [weak self] in
                self?.startOnCameraQueue(sessionID: sessionID)
            }
            return (true, old)
        }
        guard isTurn else { return nil }
        previous?.finish()
        return ActiveTake(sessionID: sessionID, cuts: stream, owner: self)
    }

    public func finish(
        session sessionID: DictationSessionID,
        audioEndTimestamp: Double
    ) -> LipCutTakeSnapshot {
        let (matched, snapshot, continuation): (Bool, LipCutTakeSnapshot, AsyncStream<LipCutFrame>.Continuation?) = lock.withLock {
            // Double-fenced: a late finish of an earlier take must NEVER stop
            // or clear a newer active take.
            guard state.activeSession == sessionID else {
                return (false, .empty, nil)
            }
            let result = LipCutTakeSnapshot(
                cameraUID: state.cameraUID,
                audioStartTimestamp: state.audioStartTimestamp,
                audioEndTimestamp: audioEndTimestamp,
                cuts: state.cuts
            )
            let cont = state.continuation
            state = State()
            return (true, result, cont)
        }
        continuation?.finish()
        if matched {
            queue.async { [weak self] in
                self?.stopOnCameraQueue(onlyIfSession: sessionID)
            }
        }
        return snapshot
    }

    public func cancel(session sessionID: DictationSessionID) {
        let (shouldStop, continuation): (Bool, AsyncStream<LipCutFrame>.Continuation?) = lock.withLock {
            guard state.activeSession == sessionID else { return (false, nil) }
            let cont = state.continuation
            state = State()
            return (true, cont)
        }
        continuation?.finish()
        guard shouldStop else { return }
        queue.async { [weak self] in
            self?.stopOnCameraQueue(onlyIfSession: sessionID)
        }
    }

    public func cancelAll() {
        let continuation: AsyncStream<LipCutFrame>.Continuation? = lock.withLock {
            let cont = state.continuation
            state = State()
            // In order with the starts, as above.
            queue.async { [weak self] in
                self?.stopOnCameraQueue(onlyIfSession: nil)
            }
            return cont
        }
        continuation?.finish()
    }

    /// Synchronous shutdown used during `applicationWillTerminate` so the camera
    /// hardware is stopped before process exit.
    public func stopSynchronouslyForTermination() {
        let continuation: AsyncStream<LipCutFrame>.Continuation? = lock.withLock {
            let cont = state.continuation
            state = State()
            return cont
        }
        continuation?.finish()
        queue.sync {
            self.stopOnCameraQueue(onlyIfSession: nil)
        }
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    /// Each output keeps its own identity even if a late timestamp maps to "now".
    final class FrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
        private weak var owner: LipCameraCapture?

        init(owner: LipCameraCapture) {
            self.owner = owner
        }

        func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            let time = LipCameraCapture.monotonicSeconds(
                for: sampleBuffer,
                knownPipelineDelaySeconds: LipCameraCapture.knownPipelineDelaySeconds(for: sampleBuffer)
            )
            guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            processPixelBuffer(image, timestampSeconds: time)
        }

        func processPixelBuffer(_ image: CVPixelBuffer, timestampSeconds: Double) {
            owner?.processPixelBuffer(image, timestampSeconds: timestampSeconds, from: self)
        }
    }

    /// Only direct synthetic frames arrive without a hardware delegate.
    func processPixelBuffer(_ pixelBuffer: CVPixelBuffer, timestampSeconds: Double, from delegate: FrameDelegate? = nil) {
        let signature = delegate == nil ? nil : Self.sampleLumaSignature(of: pixelBuffer)
        let snapshot: (session: DictationSessionID, cutter: any LipPixelBufferCutting, retain: Bool)? = lock.withLock {
            guard let active = state.activeSession, timestampSeconds.isFinite,
                  timestampSeconds >= state.audioStartTimestamp else { return nil }
            if let delegate {
                guard let runningSession, runningSession.sessionID == active, runningSession.delegate === delegate else { return nil }
            }
            // Stale frames must not suppress the new camera's first identical picture.
            if let signature {
                guard state.lastHardwareFrameSignature != signature else { return nil }
                state.lastHardwareFrameSignature = signature
            }
            if retainSnapshotCuts, state.cuts.count >= Self.maxBufferedCuts { return nil }
            if let last = state.lastProcessedTimestamp,
               timestampSeconds - last < Self.minimumFrameIntervalSeconds {
                return nil
            }
            state.lastProcessedTimestamp = timestampSeconds
            return (active, activeCutter, retainSnapshotCuts)
        }
        guard let snapshot else { return }

        // Work on pictures as they arrive; never retain `pixelBuffer` past this call.
        // Drain Objective-C Vision/CoreVideo temporaries on every single frame.
        let cut = autoreleasepool(invoking: {
            snapshot.cutter.cutLips(in: pixelBuffer, timestampSeconds: timestampSeconds)
        })
        guard cut.isValid else { return }

        // If the key was released or cancelled while cutting ran, discard silently.
        let continuation: AsyncStream<LipCutFrame>.Continuation? = lock.withLock {
            guard state.activeSession == snapshot.session else {
                return nil
            }
            if snapshot.retain {
                guard state.cuts.count < Self.maxBufferedCuts else { return nil }
                state.cuts.append(cut)
            }
            return state.continuation
        }
        continuation?.yield(cut)
    }

    /// Waits for queued camera lifecycle commands to drain (for deterministic tests).
    func drainCameraQueueForTesting() {
        queue.sync {}
    }

    // MARK: - Camera queue lifecycle

    private func startOnCameraQueue(sessionID: DictationSessionID) {
        stopOnCameraQueue(onlyIfSession: nil)
        guard lock.withLock({ state.activeSession == sessionID }) else { return }

        // Checked strictly off `@MainActor`; never prompts for permission.
        guard backend.isAuthorized() else {
            failStart(for: sessionID)
            return
        }

        // A release, cancellation or another press may have won while TCC answered.
        guard lock.withLock({ state.activeSession == sessionID }) else { return }
        let delegate = FrameDelegate(owner: self)
        guard let started = backend.startSession(delegate: delegate, queue: queue, isWanted: { [self] in
            lock.withLock { state.activeSession == sessionID }
        }) else {
            failStart(for: sessionID)
            return
        }

        let stillActive: Bool = lock.withLock {
            guard state.activeSession == sessionID else { return false }
            state.cameraUID = started.cameraUID
            runningSession = RunningSession(sessionID: sessionID, delegate: delegate, stop: started.stop)
            return true
        }
        if !stillActive {
            started.stop()
        }
    }

    private func stopOnCameraQueue(onlyIfSession sessionID: DictationSessionID?) {
        let (didStop, stop, cutterToReset): (Bool, (@Sendable () -> Void)?, any LipPixelBufferCutting) = lock.withLock {
            if let current = runningSession {
                if let sessionID, current.sessionID != sessionID {
                    return (false, nil, activeCutter)
                }
                runningSession = nil
                return (true, current.stop, activeCutter)
            }
            return (sessionID == nil, nil, activeCutter)
        }
        stop?()
        if didStop {
            cutterToReset.resetTake()
        }
    }

    private func failStart(for sessionID: DictationSessionID) {
        let cont: AsyncStream<LipCutFrame>.Continuation? = lock.withLock {
            guard state.activeSession == sessionID else { return nil }
            let existing = state.continuation
            state = State()
            return existing
        }
        cont?.finish()
    }

    /// Maps `CMSampleBuffer`'s host-clock presentation timestamp onto
    /// `LipMonotonicClock` seconds via `CMClockGetHostTimeClock()`, subtracting
    /// any known pipeline delay reported by the sample buffer / format.
    static func monotonicSeconds(
        for sampleBuffer: CMSampleBuffer,
        knownPipelineDelaySeconds pipelineDelay: Double = 0
    ) -> Double {
        let now = ContinuousClock.now
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, !pts.isIndefinite else {
            return LipMonotonicClock.seconds(for: now)
        }
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        let delta = CMTimeGetSeconds(CMTimeSubtract(pts, hostNow))
        guard delta.isFinite, abs(delta) < 2.0 else {
            return LipMonotonicClock.seconds(for: now)
        }
        let delay = (pipelineDelay.isFinite && pipelineDelay > 0 && pipelineDelay < 2.0) ? pipelineDelay : 0
        return LipMonotonicClock.seconds(for: now) + delta - delay
    }

    /// Reads any explicit pipeline/latency delay attached to the sample buffer
    /// (seconds), returning `0` when the driver does not report one.
    /// Constant delays not exposed by `CMSampleBuffer` (sensor exposure, ISP
    /// Studio Light / Center Stage, CoreAudio VPIO) are handled by `ore_sync_offset`.
    private static func knownPipelineDelaySeconds(for sampleBuffer: CMSampleBuffer) -> Double {
        if let raw = CMGetAttachment(sampleBuffer, key: "PipelineDelaySeconds" as CFString, attachmentModeOut: nil) as? NSNumber {
            let d = raw.doubleValue
            if d.isFinite, d > 0, d < 2.0 { return d }
        }
        return 0
    }

    /// Fast 16x12 luma fingerprint across a locked `CVPixelBuffer` (192 bytes,
    /// `< 10 us`) to reject exact hardware-repeated frames before cutting.
    private static func sampleLumaSignature(of pixelBuffer: CVPixelBuffer) -> [UInt8]? {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        guard w >= 16, h >= 12 else { return nil }
        var sig = [UInt8](repeating: 0, count: 16 * 12)
        if fmt == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for ry in 0..<12 {
                let row = ((ry * h) / 12) * stride
                for rx in 0..<16 {
                    let p = row + ((rx * w) / 16) * 4
                    let red = Int(ptr[p + 2]), green = Int(ptr[p + 1]), blue = Int(ptr[p])
                    let light: Int = red * 4899 + green * 9617 + blue * 1868 + 8192
                    sig[ry * 16 + rx] = UInt8(light >> 14)
                }
            }
            return sig
        }
        if (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
           let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for ry in 0..<12 {
                let row = ((ry * h) / 12) * stride
                for rx in 0..<16 {
                    sig[ry * 16 + rx] = ptr[row + (rx * w) / 16]
                }
            }
            return sig
        }
        return nil
    }
}

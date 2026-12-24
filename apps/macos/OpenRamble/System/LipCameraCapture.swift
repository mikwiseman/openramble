@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import DictationCore
import Foundation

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

extension VisionFaceFinder: LipPixelBufferCutting {
    public func cutLips(in pixelBuffer: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame {
        guard let live = try? processPixelBuffer(
            pixelBuffer,
            orientation: .up,
            timestampSeconds: timestampSeconds,
            includeReaderCuts: true
        ),
        let cuts = live.readerCuts else {
            return .unseen(at: timestampSeconds)
        }
        return LipCutFrame(
            timestampSeconds: timestampSeconds,
            lip: cuts.lip.pixels,
            face: cuts.face.pixels,
            faceSeen: true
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
        var anchors: [[Point2D]] = []
        var lastCenter: Point2D?
    }

    private struct MouthHistory {
        var ratios: [Double] = []
        var faceWidths: [Double] = []
        var mouthCenters: [Point2D] = []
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
        guard let detection = try? finder.detectPrimary(in: pixelBuffer, orientation: .up),
              let gray = GrayImage.fromPixelBuffer(pixelBuffer, orientation: .up) else {
            return .unseen(at: timestampSeconds)
        }
        return cutReader(frame: gray, detection: detection, timestampSeconds: timestampSeconds)
    }

    /// Cuts the lip reader's `96 x 96` upright greyscale lip and face frames
    /// using causal translation-preserving anchor smoothing (`smoothingWindow = 12`).
    func cutReader(frame: GrayImage, detection d: FaceDetection, timestampSeconds: Double) -> LipCutFrame {
        guard let cut = cutReaderFrame(frame: frame, detection: d) else {
            return .unseen(at: timestampSeconds)
        }
        return LipCutFrame(
            timestampSeconds: timestampSeconds,
            lip: cut.lip.pixels,
            face: cut.face.pixels,
            faceSeen: true
        )
    }

    func cutReaderFrame(frame: GrayImage, detection d: FaceDetection) -> LipReaderFrame? {
        let raw = d.readerAnchors
        let smoothed: [Point2D] = lock.withLock {
            if let prev = readerHistory.lastCenter,
               d.mouthCenter.distance(to: prev) > max(d.faceWidth * 0.5, 1.0) {
                readerHistory.anchors.removeAll(keepingCapacity: true)
            }
            readerHistory.lastCenter = d.mouthCenter
            readerHistory.anchors.append(raw)
            let limit = max(1, readerCutter.params.smoothingWindow)
            if readerHistory.anchors.count > limit {
                readerHistory.anchors.removeFirst()
            }
            return Self.causalTranslationPreservingAnchors(readerHistory.anchors)
        }
        return readerCutter.cut(optionalFrames: [frame], anchors: [smoothed]).frames.first
    }

    /// Cuts the `18 x 14` mouth-matcher frame using causal median ratio, 13-frame
    /// median `faceWidth`, and 3-frame smoothed `mouthCenter` so rounded/wide
    /// phonemes never zoom the crop box.
    func cutMouthMatcher(frame: GrayImage, detection d: FaceDetection) -> MouthMatcherFrame {
        let (r, smoothW, center): (Double, Double, Point2D) = lock.withLock {
            if let prev = mouthHistory.lastCenter,
               d.mouthCenter.distance(to: prev) > max(d.faceWidth * 0.5, 1.0) {
                mouthHistory.faceWidths.removeAll(keepingCapacity: true)
                mouthHistory.mouthCenters.removeAll(keepingCapacity: true)
            }
            mouthHistory.lastCenter = d.mouthCenter

            let rawRatio = mouthCutter.ratioScale * d.mouthWidthPixels / max(d.faceWidth, 1e-6)
            mouthHistory.ratios.append(rawRatio)
            if mouthHistory.ratios.count > Self.maxRatioHistory {
                mouthHistory.ratios.removeFirst()
            }
            mouthHistory.faceWidths.append(d.faceWidth)
            if mouthHistory.faceWidths.count > mouthCutter.faceWidthMedianWindow {
                mouthHistory.faceWidths.removeFirst()
            }
            mouthHistory.mouthCenters.append(d.mouthCenter)
            if mouthHistory.mouthCenters.count > mouthCutter.mouthCenterSmoothWindow {
                mouthHistory.mouthCenters.removeFirst()
            }

            let medRatio = min(max(TemporalFilter.median(mouthHistory.ratios), mouthCutter.minRatio), mouthCutter.maxRatio)
            let medWidth = TemporalFilter.median(mouthHistory.faceWidths)
            let invCount = 1.0 / Double(mouthHistory.mouthCenters.count)
            var sx = 0.0
            var sy = 0.0
            for p in mouthHistory.mouthCenters {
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
        guard let live = try? finder.processPixelBuffer(
            pixelBuffer,
            orientation: .up,
            timestampSeconds: timestampSeconds,
            includeReaderCuts: true,
            readerCutter: readerCutter
        ),
        let cuts = live.readerCuts else {
            return .unseen(at: timestampSeconds)
        }
        return LipCutFrame(
            timestampSeconds: timestampSeconds,
            lip: cuts.lip.pixels,
            face: cuts.face.pixels,
            faceSeen: true
        )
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
    func startSession(
        delegate: any AVCaptureVideoDataOutputSampleBufferDelegate,
        queue: DispatchQueue
    ) -> (cameraUID: String, stop: @Sendable () -> Void)?
}

private struct AVFoundationLipCameraBackend: LipCameraHardwareBackend {
    private struct SendableSession: @unchecked Sendable {
        let session: AVCaptureSession
        let output: AVCaptureVideoDataOutput
    }

    func isAuthorized() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    func startSession(
        delegate: any AVCaptureVideoDataOutputSampleBufferDelegate,
        queue: DispatchQueue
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

        captureSession.startRunning()
        guard captureSession.isRunning else {
            output.setSampleBufferDelegate(nil, queue: nil)
            captureSession.stopRunning()
            return nil
        }
        let box = SendableSession(session: captureSession, output: output)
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
public final class LipCameraCapture: NSObject, LipCameraCapturing, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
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
        var continuation: AsyncStream<LipCutFrame>.Continuation?
    }

    private struct RunningSession {
        let sessionID: DictationSessionID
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

    private let cutter: any LipPixelBufferCutting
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
        self.cutter = cutter
        self.backend = backend
        super.init()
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

    public func startCapture(
        session sessionID: DictationSessionID,
        audioStartTimestamp: Double
    ) async -> (any LipCameraTake)? {
        let (stream, continuation) = AsyncStream.makeStream(of: LipCutFrame.self)
        let (isTurn, previous): (Bool, AsyncStream<LipCutFrame>.Continuation?) = lock.withLock {
            // Held up until a newer take had begun: its turn is over.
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

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let timestampSeconds = Self.monotonicSeconds(for: sampleBuffer)
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        processPixelBuffer(imageBuffer, timestampSeconds: timestampSeconds)
    }

    /// Processes one live frame on the camera queue (also callable in unit tests
    /// without real AVFoundation hardware). Never retains `pixelBuffer`.
    func processPixelBuffer(_ pixelBuffer: CVPixelBuffer, timestampSeconds: Double) {
        let activeSession: DictationSessionID? = lock.withLock {
            guard let active = state.activeSession else { return nil }
            if state.cuts.count >= Self.maxBufferedCuts { return nil }
            if let last = state.lastProcessedTimestamp,
               timestampSeconds - last < Self.minimumFrameIntervalSeconds {
                return nil
            }
            state.lastProcessedTimestamp = timestampSeconds
            return active
        }
        guard let activeSession else { return }

        // Work on pictures as they arrive; never retain `pixelBuffer` past this call.
        // Drain Objective-C Vision/CoreVideo temporaries on every single frame.
        let cut = autoreleasepool(invoking: {
            cutter.cutLips(in: pixelBuffer, timestampSeconds: timestampSeconds)
        })
        guard cut.isValid else { return }

        // If the key was released or cancelled while Vision ran, discard silently.
        let continuation: AsyncStream<LipCutFrame>.Continuation? = lock.withLock {
            guard state.activeSession == activeSession,
                  state.cuts.count < Self.maxBufferedCuts else {
                return nil
            }
            state.cuts.append(cut)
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

        guard let started = backend.startSession(delegate: self, queue: queue) else {
            failStart(for: sessionID)
            return
        }

        let stillActive: Bool = lock.withLock {
            guard state.activeSession == sessionID else { return false }
            state.cameraUID = started.cameraUID
            runningSession = RunningSession(sessionID: sessionID, stop: started.stop)
            return true
        }
        if !stillActive {
            started.stop()
        }
    }

    private func stopOnCameraQueue(onlyIfSession sessionID: DictationSessionID?) {
        let (didStop, stop): (Bool, (@Sendable () -> Void)?) = lock.withLock {
            if let current = runningSession {
                if let sessionID, current.sessionID != sessionID {
                    return (false, nil)
                }
                runningSession = nil
                return (true, current.stop)
            }
            return (sessionID == nil, nil)
        }
        stop?()
        if didStop {
            cutter.resetTake()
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
    /// `LipMonotonicClock` seconds by subtracting the frame's age on
    /// `CMClockGetHostTimeClock()`.
    private static func monotonicSeconds(for sampleBuffer: CMSampleBuffer) -> Double {
        let now = ContinuousClock.now
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, !pts.isIndefinite else {
            return LipMonotonicClock.seconds(for: now)
        }
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        let age = CMTimeGetSeconds(CMTimeSubtract(hostNow, pts))
        guard age.isFinite, age > 0, age < 2.0 else {
            return LipMonotonicClock.seconds(for: now)
        }
        return LipMonotonicClock.seconds(for: now - .seconds(age))
    }
}

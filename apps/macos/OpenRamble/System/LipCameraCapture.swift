@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import DictationCore
import Foundation

/// Thin backend seam for `LipCameraCapture` so session lifecycle
/// (authorization, start/stop, stale `finish`, `cancel`, `deinit`) can be
/// verified deterministically without touching camera hardware.
protocol LipCameraHardwareBackend: Sendable {
    func isAuthorized() -> Bool
    func startSession(
        delegate: any AVCaptureVideoDataOutputSampleBufferDelegate,
        queue: DispatchQueue
    ) -> (cameraUID: String, stop: @Sendable () -> Void)?
}

struct AVFoundationLipCameraBackend: LipCameraHardwareBackend {
    private struct SendableSession: @unchecked Sendable {
        let session: AVCaptureSession
        let output: AVCaptureVideoDataOutput
    }

    /// Verifies that a started session is actually running; if startup failed,
    /// detaches the delegate and stops the session immediately before returning
    /// `nil`. When running, returns a stop closure that unconditionally detaches
    /// the delegate and calls `stopRunning()` (even if interrupted/transitioning).
    static func verifyStarted(
        cameraUID: String,
        isRunning: () -> Bool,
        detachDelegate: @escaping @Sendable () -> Void,
        stopRunning: @escaping @Sendable () -> Void
    ) -> (cameraUID: String, stop: @Sendable () -> Void)? {
        let cleanup: @Sendable () -> Void = {
            detachDelegate()
            stopRunning()
        }
        guard isRunning() else {
            cleanup()
            return nil
        }
        return (cameraUID: cameraUID, stop: cleanup)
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

        // Upright, not mirrored (`ANSWERS.md`).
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
        let box = SendableSession(session: captureSession, output: output)
        return Self.verifyStarted(
            cameraUID: device.uniqueID,
            isRunning: { box.session.isRunning },
            detachDelegate: { box.output.setSampleBufferDelegate(nil, queue: nil) },
            stopRunning: { box.session.stopRunning() }
        )
    }
}

/// Thin AVFoundation camera capture for "My lips".
///
/// Guarantees:
/// - Runs only during a single dictation session; never writes anything to disk
///   and drops every frame from memory as soon as `finish` or `cancel` runs.
/// - Never blocks `start`, `finish`, or `cancel`: frames are processed as they
///   arrive on a dedicated serial queue, and anything still in flight when the
///   key is released is discarded so missing frames count as `.unseen`.
/// - Delivers upright, unmirrored frames capped near 25 fps, stamped onto the
///   same `ContinuousClock` timeline as microphone capture via the host clock.
/// - Never prompts for camera permission (`start` checks `.authorized` only).
public final class LipCameraCapture: NSObject, LipCameraCapturing, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    // Keeps 24/25/29.97/30 fps intact (~5 ms jitter headroom below 33.3 ms)
    // while throttling 50/60/120 fps cameras to 25-30 fps so 25 Hz slots stay full.
    static let minimumFrameIntervalSeconds = 0.028

    private struct State {
        var activeSession: DictationSessionID?
        var cameraUID: String?
        var pictures: [TimedLipPicture] = []
        var lastProcessedAt: ContinuousClock.Instant?
    }

    private let faceFinder: any LipFaceFinding
    private let backend: any LipCameraHardwareBackend
    private let queue = DispatchQueue(label: "is.waiwai.openramble.lips-camera", qos: .userInitiated)
    private let lock = NSLock()
    private var state = State()
    private var stopRunningSession: (@Sendable () -> Void)?

    public convenience init(faceFinder: any LipFaceFinding = LiveVisionFaceFinder()) {
        self.init(faceFinder: faceFinder, backend: AVFoundationLipCameraBackend())
    }

    init(
        faceFinder: any LipFaceFinding,
        backend: any LipCameraHardwareBackend
    ) {
        self.faceFinder = faceFinder
        self.backend = backend
        super.init()
    }

    deinit {
        let stop = lock.withLock { () -> (@Sendable () -> Void)? in
            let current = stopRunningSession
            stopRunningSession = nil
            return current
        }
        if let stop {
            queue.async { stop() }
        }
    }

    public func start(session sessionID: DictationSessionID) {
        lock.withLock {
            state = State(activeSession: sessionID, cameraUID: nil, pictures: [], lastProcessedAt: nil)
        }

        queue.async { [weak self] in
            self?.startOnCameraQueue(sessionID: sessionID)
        }
    }

    public func finish(session sessionID: DictationSessionID) -> LipCameraTakeSnapshot {
        let (matched, snapshot): (Bool, LipCameraTakeSnapshot) = lock.withLock {
            guard state.activeSession == sessionID else { return (false, .empty) }
            let result = LipCameraTakeSnapshot(cameraUID: state.cameraUID, pictures: state.pictures)
            state = State()
            return (true, result)
        }
        if matched {
            queue.async { [weak self] in
                self?.stopOnCameraQueue()
            }
        }
        return snapshot
    }

    public func cancel(session sessionID: DictationSessionID) {
        let shouldStop: Bool = lock.withLock {
            guard state.activeSession == sessionID else { return false }
            state = State()
            return true
        }
        guard shouldStop else { return }
        queue.async { [weak self] in
            self?.stopOnCameraQueue()
        }
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let capturedAt = Self.continuousInstant(for: sampleBuffer)
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        processPixelBuffer(imageBuffer, capturedAt: capturedAt)
    }

    func processPixelBuffer(
        _ imageBuffer: CVPixelBuffer,
        capturedAt: ContinuousClock.Instant
    ) {
        let activeSession: DictationSessionID? = lock.withLock {
            guard let active = state.activeSession else { return nil }
            if let last = state.lastProcessedAt {
                let elapsed = last.duration(to: capturedAt)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                if seconds < Self.minimumFrameIntervalSeconds {
                    return nil
                }
            }
            state.lastProcessedAt = capturedAt
            return active
        }
        guard let activeSession else { return }

        // Work on pictures as they arrive; never retain `imageBuffer` past this call.
        // Drain Objective-C Vision/CoreVideo temporaries on every single frame.
        guard let picture = autoreleasepool(invoking: { faceFinder.findLips(in: imageBuffer) }) else {
            return
        }

        // If the key was released while face detection ran, discard silently.
        lock.withLock {
            guard state.activeSession == activeSession else { return }
            state.pictures.append(TimedLipPicture(capturedAt: capturedAt, picture: picture))
        }
    }

    // MARK: - Camera queue lifecycle

    private func startOnCameraQueue(sessionID: DictationSessionID) {
        stopOnCameraQueue()
        guard lock.withLock({ state.activeSession == sessionID }) else { return }
        guard backend.isAuthorized() else { return }
        guard let started = backend.startSession(delegate: self, queue: queue) else {
            lock.withLock {
                if state.activeSession == sessionID {
                    state = State()
                }
            }
            return
        }

        let stillActive: Bool = lock.withLock {
            guard state.activeSession == sessionID else { return false }
            state.cameraUID = started.cameraUID
            stopRunningSession = started.stop
            return true
        }
        if !stillActive {
            started.stop()
        }
    }

    private func stopOnCameraQueue() {
        let stop = lock.withLock { () -> (@Sendable () -> Void)? in
            let current = stopRunningSession
            stopRunningSession = nil
            return current
        }
        stop?()
        faceFinder.resetTake()
    }

    /// Maps `CMSampleBuffer`'s host-clock presentation timestamp onto
    /// `ContinuousClock.Instant` by subtracting the frame's age on
    /// `CMClockGetHostTimeClock()`.
    private static func continuousInstant(for sampleBuffer: CMSampleBuffer) -> ContinuousClock.Instant {
        let now = ContinuousClock.now
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, !pts.isIndefinite else { return now }
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        let age = CMTimeGetSeconds(CMTimeSubtract(hostNow, pts))
        guard age.isFinite, age > 0, age < 2.0 else { return now }
        return now - .seconds(age)
    }
}

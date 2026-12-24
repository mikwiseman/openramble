@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import DictationCore
import Foundation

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
    private static let minimumFrameIntervalSeconds = 0.036 // ~25 fps cap

    private struct State {
        var activeSession: DictationSessionID?
        var cameraUID: String?
        var pictures: [TimedLipPicture] = []
        var lastProcessedAt: ContinuousClock.Instant?
    }

    private let faceFinder: any LipFaceFinding
    private let isCameraAuthorized: @Sendable () -> Bool
    private let queue = DispatchQueue(label: "is.waiwai.openramble.lips-camera", qos: .userInitiated)
    private let lock = NSLock()
    private var state = State()
    private var session: AVCaptureSession?

    public convenience init(faceFinder: any LipFaceFinding = UnavailableLipFaceFinder()) {
        self.init(
            faceFinder: faceFinder,
            isCameraAuthorized: { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }
        )
    }

    init(
        faceFinder: any LipFaceFinding,
        isCameraAuthorized: @escaping @Sendable () -> Bool
    ) {
        self.faceFinder = faceFinder
        self.isCameraAuthorized = isCameraAuthorized
        super.init()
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
        let snapshot: LipCameraTakeSnapshot = lock.withLock {
            guard state.activeSession == sessionID else { return .empty }
            let result = LipCameraTakeSnapshot(cameraUID: state.cameraUID, pictures: state.pictures)
            state = State()
            return result
        }
        queue.async { [weak self] in
            self?.stopOnCameraQueue()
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
        guard let activeSession,
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        // Work on pictures as they arrive; never retain `imageBuffer` past this call.
        guard let picture = faceFinder.findLips(in: imageBuffer) else { return }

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
        guard isCameraAuthorized() else { return }
        guard let device = AVCaptureDevice.default(for: .video) else { return }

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
            return
        }
        captureSession.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard captureSession.canAddOutput(output) else {
            captureSession.commitConfiguration()
            return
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

        let stillActive: Bool = lock.withLock {
            guard state.activeSession == sessionID else { return false }
            state.cameraUID = device.uniqueID
            return true
        }
        guard stillActive else { return }

        session = captureSession
        captureSession.startRunning()
    }

    private func stopOnCameraQueue() {
        guard let active = session else { return }
        session = nil
        if active.isRunning {
            active.stopRunning()
        }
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

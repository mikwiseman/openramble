@preconcurrency import AVFoundation
import AppKit
import CoreMedia
import CoreVideo
import DictationAudio
import DictationCore
import Foundation
import os
@preconcurrency import ScreenCaptureKit

/// Local screen capture for OpenRamble. ScreenCaptureKit supplies display
/// frames; the existing MeetingCapture supplies aligned 16 kHz audio through
/// `audioSink`, so WAV, transcription and AAC share one recording timeline.
@MainActor
public final class ScreenRecordingCapture: NSObject, ScreenRecordingCapturing, SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let media = ScreenMediaState()
    private let sink: ScreenAudioSink
    private let directory: URL
    private(set) var options: ScreenRecordingOptions
    private let onFailure: @Sendable (String) -> Void
    private let onBubbleChange: @MainActor (ScreenRecordingOptions) -> Void

    private var display: SCDisplay?
    private var displayOptionName: String?
    private var stream: SCStream?
    private var cameraSession: AVCaptureSession?
    private var cameraQueue: DispatchQueue?
    private var cameraObservers: [NSObjectProtocol] = []
    private var overlay: CameraBubbleOverlay?
    private var prepared = false
    private var recording = false
    private var stopping = false
    /// One capture belongs to one recording. The audio writer can outlive the camera.
    private let ended = OSAllocatedUnfairLock(initialState: false)
    private var cameraEnded: Bool { ended.withLock { $0 } }
    var cameraPermission = CameraPermission()

    struct CameraPermission: Sendable {
        var status: @Sendable () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .video) }
        var ask: @Sendable () async -> Bool = { await AVCaptureDevice.requestAccess(for: .video) }
    }

    public init(directory: URL,
         options: ScreenRecordingOptions,
         onFailure: @escaping @Sendable (String) -> Void = { _ in },
         onBubbleChange: @escaping @MainActor (ScreenRecordingOptions) -> Void = { _ in }) {
        self.directory = directory
        self.options = options
        self.onFailure = onFailure
        self.onBubbleChange = onBubbleChange
        sink = ScreenAudioSink(media: media)
        super.init()
    }

    public var audioSink: any MeetingAudioBlockSink { sink }
    public var outputURL: URL? { media.finishedURL }
    public var displayName: String? { displayOptionName }

    /// The static list used by the preflight panel. Names are intentionally
    /// display names only; no window titles or file names leave this layer.
    public static func displays() async throws -> [ScreenDisplayOption] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return content.displays.map { display in
            let name = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
            })?.localizedName ?? L10n.tr("Display %@", String(describing: display.displayID))
            return ScreenDisplayOption(id: display.displayID, name: name)
        }
    }

    public func prepare() async throws {
        guard !recording else { throw ScreenRecordingError.alreadyRecording }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let selectedID = options.displayID ?? mainDisplayID() ?? content.displays.first?.displayID
        guard let selectedID,
              let selected = content.displays.first(where: { $0.displayID == selectedID }) else {
            throw ScreenRecordingError.noDisplay
        }
        display = selected
        options.displayID = selected.displayID
        displayOptionName = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == selected.displayID
        })?.localizedName ?? L10n.tr("Display %@", String(describing: selected.displayID))

        if options.cameraEnabled {
            try await prepareCamera()
        }
        prepared = true
    }

    public func start() async throws {
        guard !recording else { throw ScreenRecordingError.alreadyRecording }
        if !prepared { try await prepare() }
        guard let display else { throw ScreenRecordingError.notPrepared }
        let size = ScreenBubbleGeometry.videoSize(width: display.width, height: display.height)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporaryURL = directory.appendingPathComponent("video.mp4.incomplete", isDirectory: false)
        try? FileManager.default.removeItem(at: temporaryURL)
        let writer = try ScreenMovieWriter(url: temporaryURL, width: size.width, height: size.height,
                                           quality: options.videoQuality)
        media.configure(writer: writer, width: size.width, height: size.height,
                        scale: options.bubbleScale, position: options.bubblePosition,
                        cameraEnabled: options.cameraEnabled)
        media.setInitialAnchorIfNeeded()

        do {
            if options.cameraEnabled {
                try showOverlay()
            }
            let current = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard !cameraEnded else { throw CancellationError() }
            let ownApps = current.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = size.width
            config.height = size.height
            config.minimumFrameInterval = writer.frameInterval
            config.queueDepth = 5
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = true
            config.ignoreShadowsDisplay = true
            config.shouldBeOpaque = true
            // System audio is written from MeetingCapture's Core Audio tap so
            // it is aligned with the WAV and does not get captured a second time.
            config.capturesAudio = false
            let newStream = SCStream(filter: filter, configuration: config, delegate: self)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: media.queue)
            stream = newStream
            media.setAccepting(true)
            try await newStream.startCapture()
            recording = true
        } catch {
            cleanupFailedStart()
            throw error
        }
    }

    public func pause() async throws {
        guard recording, let stream else { throw ScreenRecordingError.notRecording }
        media.setAccepting(false)
        try await stream.stopCapture()
        recording = false
    }

    public func resume() async throws {
        guard !recording, let stream else { throw ScreenRecordingError.notRecording }
        media.setAccepting(true)
        do {
            try await stream.startCapture()
            if options.cameraEnabled, overlay == nil { try showOverlay() }
            recording = true
        } catch {
            media.setAccepting(false)
            throw error
        }
    }

    public func endCamera() {
        ended.withLock { $0 = true }
        media.setCameraEnabled(false)
        hideOverlay()
        stopCamera()
    }

    public func stop() async throws {
        endCamera()
        guard (recording || stream != nil || prepared || cameraSession != nil), !stopping else {
            throw ScreenRecordingError.notRecording
        }
        stopping = true
        defer { stopping = false }
        recording = false
        media.setAccepting(false)
        if let stream {
            try? await stream.stopCapture()
        }
        self.stream = nil
        guard let writer = media.detachWriter() else {
            prepared = false
            return
        }
        do {
            try await writer.finish()
            let finalURL = directory.appendingPathComponent("video.mp4", isDirectory: false)
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.moveItem(at: writer.outputURL, to: finalURL)
            media.setFinishedURL(finalURL)
            prepared = false
        } catch {
            media.cancelWriter()
            prepared = false
            throw error
        }
    }

    public func updateCameraEnabled(_ enabled: Bool) async throws {
        try await updateCameraEnabled(enabled) {
            try await prepareCamera()
            guard !cameraEnded else { throw CancellationError() }
            if recording || stream != nil || prepared { try showOverlay() }
        }
    }

    /// The option and the movie should only change once the bubble is in place.
    func updateCameraEnabled(_ enabled: Bool, opening: @MainActor () async throws -> Void) async throws {
        guard !cameraEnded else { throw CancellationError() }
        guard options.cameraEnabled != enabled else { return }
        if enabled {
            do {
                try await opening()
                guard !cameraEnded else { throw CancellationError() }
                options.cameraEnabled = true
                media.setCameraEnabled(true)
            } catch {
                hideOverlay()
                stopCamera()
                throw error
            }
        } else {
            removeCamera()
        }
        onBubbleChange(options)
    }

    private func removeCamera() {
        options.cameraEnabled = false
        media.setCameraEnabled(false)
        hideOverlay()
        stopCamera()
    }

    public func updateBubblePosition(_ position: NormalizedPoint) {
        options.bubblePosition = position
        media.setBubble(scale: options.bubbleScale, position: position)
        overlay?.updatePosition(position)
        onBubbleChange(options)
    }

    // MARK: - SCStreamOutput / SCStreamDelegate

    nonisolated public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        let box = SendableSampleBuffer(sampleBuffer)
        media.queue.async { [media] in media.appendVideo(box.value) }
    }

    nonisolated public func stream(_ stream: SCStream, didStopWithError error: Error) {
        media.setAccepting(false)
        Task { @MainActor [weak self] in
            guard let self, !self.stopping else { return }
            self.recording = false
            self.onFailure(error.localizedDescription)
        }
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    nonisolated public func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        media.setCameraBuffer(image)
    }

    private func prepareCamera() async throws {
        guard !cameraEnded else { throw CancellationError() }
        switch cameraPermission.status() {
        case .authorized:
            break
        case .notDetermined:
            let isAllowed = await cameraPermission.ask()
            // Nobody would turn it off any more.
            guard !cameraEnded else { throw CancellationError() }
            guard isAllowed else { throw ScreenRecordingError.permissionDenied(L10n.tr("Camera")) }
        case .restricted:
            throw ScreenRecordingError.cameraRestricted
        case .denied:
            throw ScreenRecordingError.permissionDenied(L10n.tr("Camera"))
        @unknown default:
            throw ScreenRecordingError.permissionDenied(L10n.tr("Camera"))
        }
        if cameraSession != nil { return }
        guard let device = AVCaptureDevice.default(for: .video) else { throw ScreenRecordingError.cameraUnavailable }
        let session = AVCaptureSession()
        session.beginConfiguration()
        session.sessionPreset = .high
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw ScreenRecordingError.cameraUnavailable }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        let queue = DispatchQueue(label: "is.waiwai.openramble.camera", qos: .userInitiated)
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw ScreenRecordingError.cameraUnavailable }
        session.addOutput(output)
        session.commitConfiguration()
        try await startCamera(session, on: queue) { session in
            session.startRunning()
            return session.isRunning
        }
    }

    /// The session can fail after accepting both the input and the output.
    func startCamera(_ session: AVCaptureSession, on queue: DispatchQueue,
                     start: @escaping @Sendable (AVCaptureSession) -> Bool) async throws {
        guard !cameraEnded else { throw CancellationError() }
        cameraSession = session
        cameraQueue = queue
        let box = SendableCaptureSession(session)
        // The display continues to deliver frames after a webcam is unplugged.
        for name in [AVCaptureSession.didStopRunningNotification, AVCaptureSession.runtimeErrorNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.cameraSession === box.value else { return }
                    self.removeCamera()
                    self.onBubbleChange(self.options)
                }
            }
            cameraObservers.append(observer)
        }
        let running = await withCheckedContinuation { answer in
            queue.async { [ended] in
                let wanted = !ended.withLock { $0 }
                answer.resume(returning: wanted && start(box.value))
            }
        }
        guard !cameraEnded else { throw CancellationError() }
        guard cameraSession === session else { throw ScreenRecordingError.cameraUnavailable }
        guard running else {
            stopCamera()
            throw ScreenRecordingError.cameraUnavailable
        }
    }

    private func showOverlay() throws {
        guard let session = cameraSession, let display else { throw ScreenRecordingError.cameraUnavailable }
        let overlay = CameraBubbleOverlay()
        try overlay.show(session: session,
                         displayID: display.displayID,
                         scale: options.bubbleScale,
                         position: options.bubblePosition) { [weak self] position, scale in
            guard let self else { return }
            self.options.bubblePosition = position
            self.options.bubbleScale = scale
            self.media.setBubble(scale: scale, position: position)
            self.onBubbleChange(self.options)
        }
        self.overlay = overlay
    }

    private func hideOverlay() {
        overlay?.hide()
        overlay = nil
    }

    private func stopCamera() {
        for observer in cameraObservers { NotificationCenter.default.removeObserver(observer) }
        cameraObservers.removeAll()
        let session = cameraSession
        cameraSession = nil
        if let session {
            let box = SendableCaptureSession(session)
            cameraQueue?.async { box.value.stopRunning() }
        }
        cameraQueue = nil
        media.setCameraBuffer(nil)
    }

    private func cleanupFailedStart() {
        media.setAccepting(false)
        stream = nil
        hideOverlay()
        stopCamera()
        media.cancelWriter()
        prepared = false
    }

    private func mainDisplayID() -> UInt32? {
        let number = NSScreen.main?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number?.uint32Value
    }
}

final class ScreenMediaState: @unchecked Sendable {
    let queue = DispatchQueue(label: "is.waiwai.openramble.screen-media", qos: .userInitiated)
    private var writer: ScreenMovieWriter?
    private var compositor: ScreenFrameCompositor?
    private var accepting = false
    private var cameraEnabled = false
    private var cameraBuffer: CVPixelBuffer?
    private var scale = 0.20
    private var position = NormalizedPoint(x: 0.15, y: 0.82)
    private var anchorHost: UInt64?
    private var anchorFrame = 0
    private var firstHost: UInt64?
    private var fallbackTime = CMTime.zero
    private var firstVideoFrameWritten = false
    private var finished: URL?

    var finishedURL: URL? { queue.sync { finished } }

    func configure(writer: ScreenMovieWriter, width: Int, height: Int, scale: Double, position: NormalizedPoint, cameraEnabled: Bool) {
        queue.sync {
            self.writer = writer
            self.compositor = try? ScreenFrameCompositor(width: width, height: height)
            self.scale = ScreenBubbleGeometry.clampedScale(scale)
            self.position = position
            self.cameraEnabled = cameraEnabled
            // Audio may begin before ScreenCaptureKit starts. Keep accepting
            // aligned PCM immediately; `setAccepting` gates only video.
            self.accepting = true
            self.fallbackTime = .zero
            self.firstVideoFrameWritten = false
            self.firstHost = nil
            self.finished = nil
        }
    }

    func setInitialAnchorIfNeeded() {
        queue.sync {
            if anchorHost == nil {
                anchorHost = Self.hostNanoseconds()
                anchorFrame = 0
            }
        }
    }

    func anchor(hostNanoseconds: UInt64, frame: Int) {
        queue.async {
            self.anchorHost = hostNanoseconds
            self.anchorFrame = max(0, frame)
            self.firstHost = nil
            self.fallbackTime = CMTime(value: CMTimeValue(self.anchorFrame), timescale: 16_000)
        }
    }

    func receiveAudio(microphone: [Float], system: [Float], startFrame: Int) {
        queue.async {
            guard let writer = self.writer else { return }
            _ = writer.appendAudio(microphone: microphone, system: system, startFrame: startFrame)
        }
    }

    var hasCameraFrame: Bool { queue.sync { cameraBuffer != nil } }

    func setAccepting(_ value: Bool) {
        queue.async {
            self.accepting = value
            if !value { self.cameraBuffer = nil }
        }
    }

    func setCameraEnabled(_ value: Bool) {
        queue.async {
            self.cameraEnabled = value
            if !value { self.cameraBuffer = nil }
        }
    }
    func setBubble(scale: Double, position: NormalizedPoint) {
        queue.async {
            self.scale = ScreenBubbleGeometry.clampedScale(scale)
            self.position = position
        }
    }
    func setCameraBuffer(_ buffer: CVPixelBuffer?) {
        let box = SendablePixelBuffer(buffer)
        // The separate preview can stay live during a pause. Its pictures
        // must never supply the first movie frame after Resume.
        queue.async {
            self.cameraBuffer = self.accepting && self.cameraEnabled ? box.value : nil
        }
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard accepting,
              CMSampleBufferIsValid(sampleBuffer),
              let image = CMSampleBufferGetImageBuffer(sampleBuffer),
              let writer,
              let compositor else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let host = Self.hostNanoseconds(timestamp)
        let frameTime: CMTime
        if let host, let anchorHost {
            let delta = max(Int64.min / 2, Int64(bitPattern: host) - Int64(bitPattern: anchorHost))
            let frames = anchorFrame + Int((Double(delta) / 1_000_000_000 * 16_000).rounded())
            frameTime = CMTime(value: CMTimeValue(max(0, frames)), timescale: 16_000)
        } else {
            frameTime = fallbackTime
        }
        fallbackTime = frameTime + writer.frameInterval
        guard let output = compositor.frame(screen: image,
                                            camera: cameraEnabled ? cameraBuffer : nil,
                                            scale: scale,
                                            position: position) else { return }
        // ScreenCaptureKit may deliver its first frame a few hundred
        // milliseconds after the audio clock starts. Present that real first
        // frame at t=0 instead of leaving an artificial black opening in the
        // movie; later frames keep their aligned timestamps.
        let presentationTime = firstVideoFrameWritten ? frameTime : .zero
        firstVideoFrameWritten = true
        _ = writer.appendVideo(output, at: presentationTime)
    }

    func detachWriter() -> ScreenMovieWriter? {
        queue.sync {
            accepting = false
            let result = writer
            writer = nil
            compositor = nil
            return result
        }
    }

    func cancelWriter() { queue.sync { writer?.cancel(); writer = nil; compositor = nil } }
    func setFinishedURL(_ url: URL) { queue.sync { self.finished = url } }

    private static func hostNanoseconds(_ time: CMTime? = nil) -> UInt64? {
        if time == nil {
            return UInt64(max(0, AVAudioTime.seconds(forHostTime: mach_absolute_time()) * 1_000_000_000))
        }
        guard let time else { return nil }
        guard time.isValid else { return nil }
        let converted = CMTimeConvertScale(time, timescale: 1_000_000_000, method: .quickTime)
        guard converted.isValid, converted.value >= 0 else { return nil }
        return UInt64(converted.value)
    }
}

private struct SendableSampleBuffer: @unchecked Sendable {
    let value: CMSampleBuffer
    init(_ value: CMSampleBuffer) { self.value = value }
}

private struct SendablePixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer?
    init(_ value: CVPixelBuffer?) { self.value = value }
}

private struct SendableCaptureSession: @unchecked Sendable {
    let value: AVCaptureSession
    init(_ value: AVCaptureSession) { self.value = value }
}

private final class ScreenAudioSink: MeetingAudioBlockSink, @unchecked Sendable {
    private let media: ScreenMediaState
    init(media: ScreenMediaState) { self.media = media }
    func receive(microphone: [Float], system: [Float], startFrame: Int) {
        media.receiveAudio(microphone: microphone, system: system, startFrame: startFrame)
    }
    func anchor(hostNanoseconds: UInt64, frame: Int) {
        media.anchor(hostNanoseconds: hostNanoseconds, frame: frame)
    }
}

import AVFoundation
import CoreImage
import Vision

/// The camera that is built into a MacBook, as Ramble itself opens it: 640 by
/// 480, not mirrored. An iPhone nearby is passed over.
@MainActor
public final class MacEye: Eye {
    private var camera: Camera?
    private var watch: (any NSObjectProtocol)?
    /// Which opening this is, as in `MacEar`.
    private var turn = 0

    private let bitRate: Int

    public init(bitRate: Int = 2_500_000) { self.bitRate = bitRate }

    public var sight: Sight? { camera?.sight }

    public func open(lost: @escaping @MainActor () -> Void) async throws {
        close()
        let mine = turn
        let isAllowed = await AVCaptureDevice.requestAccess(for: .video)
        guard mine == turn else { throw EyeTrouble.broken }
        guard isAllowed else { throw EyeTrouble.notAllowed }
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
        // Behind a shut lid it is still in the list, and sees nothing.
        guard let device = found.devices.first(where: { !$0.isContinuityCamera && !$0.isSuspended }) else { throw EyeTrouble.notFound }
        let camera = try Camera(device, bitRate: bitRate)
        self.camera = camera
        let isRunning = await camera.start()
        // `close()` has stopped this one already.
        guard mine == turn else { throw EyeTrouble.broken }
        guard isRunning else {
            close()
            throw EyeTrouble.broken
        }
        watch = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated(lost)
        }
    }

    public func close() {
        turn += 1
        if let watch { NotificationCenter.default.removeObserver(watch) }
        watch = nil
        camera?.stop()
        camera = nil
    }

    public func film(into file: URL) throws {
        guard let camera else { throw EyeTrouble.broken }
        try camera.film(into: file)
    }

    public func cut() async throws -> Film {
        guard let camera else { throw EyeTrouble.broken }
        return try await camera.cut()
    }
}

/// The camera at work. Everything of it happens on its own queue.
private final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// A face is looked for in every so many pictures, and every so many are shown.
    private static let (looking, showing) = (10, 3)

    private let queue = DispatchQueue(label: "voices.eye", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let context = CIContext()
    private var count = 0
    private var hasFace = false
    private var writer: FilmWriter?
    private var size = (width: 0, height: 0)

    private let lock = NSLock()
    private var seen: Sight?
    var sight: Sight? { lock.withLock { seen } }

    private let bitRate: Int

    init(_ device: AVCaptureDevice, bitRate: Int) throws {
        self.bitRate = bitRate
        super.init()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = session.canSetSessionPreset(.vga640x480) ? .vga640x480 : .medium
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw EyeTrouble.broken }
        session.addInput(input)
        session.addOutput(output)
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }

    /// Says whether it runs and has seen something, after four seconds at the latest.
    func start() async -> Bool {
        let isRunning = await withCheckedContinuation { said in
            queue.async {
                self.session.startRunning()
                said.resume(returning: self.session.isRunning)
            }
        }
        guard isRunning else { return false }
        for _ in 0 ..< 80 where sight == nil { try? await Task.sleep(for: .milliseconds(50)) }
        return sight != nil
    }

    func stop() {
        queue.async {
            self.writer?.cancel()
            self.writer = nil
            self.session.stopRunning()
        }
    }

    func film(into file: URL) throws {
        try queue.sync {
            writer?.cancel()
            writer = try FilmWriter(file: file, width: size.width, height: size.height, bitRate: bitRate)
        }
    }

    func cut() async throws -> Film {
        let writer = queue.sync { defer { self.writer = nil }; return Kept(value: self.writer) }
        guard let film = writer.value else { throw EyeTrouble.broken }
        return try await film.finish()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput picture: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = picture.imageBuffer else { return }
        size = (CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels))
        let isLooked = count % Self.looking == 0
        if isLooked { hasFace = Self.isFace(in: pixels) }
        // The clock of a camera can be another one than that of the microphones.
        let host = CMClockGetHostTimeClock()
        let time = CMSyncConvertTime(picture.presentationTimeStamp, from: session.synchronizationClock ?? host, to: host)
        writer?.add(picture, at: time, hasFace: isLooked ? hasFace : nil)
        if count % Self.showing == 0 { show(pixels) }
        count += 1
    }

    private func show(_ pixels: CVPixelBuffer) {
        let small = CIImage(cvPixelBuffer: pixels).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let jpeg = context.jpegRepresentation(of: small, colorSpace: space) else { return }
        lock.withLock { seen = Sight(picture: jpeg, isFaceThere: hasFace) }
    }

    private static func isFace(in pixels: CVPixelBuffer) -> Bool {
        let looks = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels).perform([looks])
        return looks.results?.isEmpty == false
    }
}

/// Hands a thing over from one queue to another that never use it at once.
private struct Kept<Value>: @unchecked Sendable { let value: Value }

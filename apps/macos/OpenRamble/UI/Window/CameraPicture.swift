import AVFoundation
import AppKit
import SwiftUI
import os

/// What the camera sees, mirrored as in a mirror. The camera runs only while
/// this is on the page.
struct CameraPicture: NSViewRepresentable {
    let state: AppState

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        guard state.screenPreviewIsLive else { view.stop(); return }
        state.stopScreenPreview = { [weak view] in view?.stop() }
        view.start { [weak state] in state?.screenPreviewUnavailable() }
    }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }

    final class Surface: NSView {
        private let camera = Camera()
        private lazy var picture: AVCaptureVideoPreviewLayer = {
            let picture = AVCaptureVideoPreviewLayer(session: camera.session)
            picture.videoGravity = .resizeAspectFill
            if let connection = picture.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
            return picture
        }()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = CALayer()
            layer?.masksToBounds = true
            layer?.addSublayer(picture)
        }

        required init?(coder: NSCoder) { nil }

        private var request: UUID?

        func start(failed: @escaping @MainActor @Sendable () -> Void) {
            guard request == nil else { return }
            let id = UUID()
            request = id
            camera.start(id: id) { [weak self] in
                guard self?.request == id else { return }
                failed()
            }
        }

        func stop() {
            request = nil
            camera.stop()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.frame = bounds
            CATransaction.commit()
        }
    }
}

/// The camera is opened and closed on a queue of its own: both take longer than
/// a page may wait.
private final class Camera: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "is.waiwai.openramble.camera-picture", qos: .userInitiated)
    private var isSetUp = false
    private let wanted = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    func start(id: UUID, failed: @escaping @MainActor @Sendable () -> Void) {
        wanted.withLock { $0 = id }
        queue.async { [self] in
            guard wanted.withLock({ $0 == id }) else { return }
            if !isSetUp {
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input) else {
                    Task { @MainActor in failed() }
                    return
                }
                session.beginConfiguration()
                session.sessionPreset = .high
                session.addInput(input)
                session.commitConfiguration()
                isSetUp = true
            }
            guard wanted.withLock({ $0 == id }) else { return }
            if !session.isRunning { session.startRunning() }
            if !session.isRunning { Task { @MainActor in failed() } }
        }
    }

    func stop() {
        wanted.withLock { $0 = nil }
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }
}

import AVFoundation
import AppKit
import DictationCore
import SwiftUI

/// A dark studio preview stage for positioning the live camera bubble directly.
struct ScreenCameraPreview: View {
    let cameraAvailable: Bool
    let bubbleScale: Double
    let bubblePosition: NormalizedPoint
    let onPositionChanged: (NormalizedPoint) -> Void
    @State private var dragStartPosition: NormalizedPoint?
    @State private var isDragging = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let diameter = min(size.width, size.height) * ScreenBubbleGeometry.clampedScale(bubbleScale)
            let position = ScreenBubbleGeometry.clampedPosition(bubblePosition, scale: bubbleScale, in: size)
            let x = position.x * size.width
            let y = position.y * size.height

            ZStack {
                RoundedRectangle(cornerRadius: GlassTokens.Radius.card, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.08, green: 0.09, blue: 0.11), Color(red: 0.04, green: 0.04, blue: 0.055)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: GlassTokens.Radius.card, style: .continuous)
                            .strokeBorder(.white.opacity(0.10), lineWidth: 0.75)
                    }
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "display")
                                .font(.system(size: 20, weight: .light))
                                .foregroundStyle(.white.opacity(0.28))
                            Text(L10n.tr("Your display"))
                                .font(.small.weight(.medium))
                                .foregroundStyle(.white.opacity(0.38))
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        Text(L10n.tr("Drag to position"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(.white.opacity(0.08), in: Capsule(style: .continuous))
                            .padding(10)
                            .opacity(isDragging ? 0 : 1)
                            .animation(.easeOut(duration: 0.15), value: isDragging)
                    }

                Group {
                    if cameraAvailable {
                        CameraPreviewSurface()
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            .overlay {
                                Image(systemName: "video.slash")
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                    }
                }
                .frame(width: diameter, height: diameter)
                .overlay(Circle().stroke(.white.opacity(isDragging ? 0.98 : 0.82), lineWidth: isDragging ? 2 : 1.5))
                .shadow(color: .black.opacity(0.42), radius: isDragging ? 12 : 8, y: isDragging ? 5 : 3)
                .scaleEffect(isDragging ? 1.04 : 1)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("screen-preview"))
                        .onChanged { value in
                            if !isDragging { isDragging = true }
                            let start = dragStartPosition ?? position
                            if dragStartPosition == nil { dragStartPosition = start }
                            let next = ScreenBubbleGeometry.clampedPosition(
                                NormalizedPoint(
                                    x: start.x + value.translation.width / max(size.width, 1),
                                    y: start.y + value.translation.height / max(size.height, 1)
                                ),
                                scale: bubbleScale,
                                in: size
                            )
                            onPositionChanged(next)
                        }
                        .onEnded { _ in
                            dragStartPosition = nil
                            isDragging = false
                        }
                )
                .position(x: x, y: y)
                .animation(.easeOut(duration: 0.12), value: diameter)
                .animation(.spring(duration: 0.18, bounce: 0.2), value: isDragging)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 190)
        .coordinateSpace(name: "screen-preview")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cameraAvailable ? L10n.tr("Live camera bubble preview") : L10n.tr("Camera preview unavailable"))
        .accessibilityHint(L10n.tr("Drag to move the camera bubble"))
    }
}

private struct CameraPreviewSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> CameraPreviewNSView { CameraPreviewNSView() }

    func updateNSView(_ view: CameraPreviewNSView, context: Context) {
        view.startIfNeeded()
    }

    static func dismantleNSView(_ view: CameraPreviewNSView, coordinator: ()) {
        view.stop()
    }
}

private final class CameraPreviewNSView: NSView {
    private let sessionBox = CameraPreviewSessionBox()
    private lazy var previewLayer: AVCaptureVideoPreviewLayer = {
        let layer = AVCaptureVideoPreviewLayer(session: sessionBox.session)
        layer.videoGravity = .resizeAspectFill
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        return layer
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { nil }

    func startIfNeeded() { sessionBox.start() }
    func stop() { sessionBox.stop() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        layer?.cornerRadius = bounds.width / 2
        CATransaction.commit()
    }
}

private final class CameraPreviewSessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "is.waiwai.openramble.camera-preview", qos: .userInitiated)
    private var configured = false

    func start() {
        queue.async { [self] in
            if !configured {
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input) else { return }
                session.beginConfiguration()
                session.sessionPreset = .high
                session.addInput(input)
                session.commitConfiguration()
                configured = true
            }
            guard !session.isRunning else { return }
            session.startRunning()
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }
}

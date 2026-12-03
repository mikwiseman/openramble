import AVFoundation
import AppKit
import DictationCore
import SwiftUI

/// The display as a soft block, with the live camera bubble to drag into place.
struct ScreenCameraPreview: View {
    let cameraAvailable: Bool
    let bubbleScale: Double
    let bubblePosition: NormalizedPoint
    let onPositionChanged: (NormalizedPoint) -> Void
    @State private var dragStartPosition: NormalizedPoint?
    @State private var isDragging = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let diameter = min(size.width, size.height) * ScreenBubbleGeometry.clampedScale(bubbleScale)
            let position = ScreenBubbleGeometry.clampedPosition(bubblePosition, scale: bubbleScale, in: size)
            let x = position.x * size.width
            let y = position.y * size.height

            ZStack {
                RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous)
                    .fill(Bauspiel.Palette.soft)
                    .overlay {
                        if contrast == .increased {
                            RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous)
                                .strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                        }
                    }
                    .overlay {
                        VStack(spacing: 6) {
                            ToolIcon(symbol: "display", size: 20)
                            LabelText(L10n.tr("Your display"), role: Bauspiel.Typography.smallLabel)
                        }
                        .foregroundStyle(Bauspiel.Palette.grey)
                    }
                    .overlay(alignment: .topTrailing) {
                        LabelText(L10n.tr("Drag to position"), role: Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous))
                            .padding(10)
                            .opacity(isDragging ? 0 : 1)
                            .animation(Bauspiel.Motion.quick, value: isDragging)
                    }

                Group {
                    if cameraAvailable {
                        CameraPreviewSurface()
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Bauspiel.Palette.soft3)
                            .overlay {
                                ToolIcon(symbol: "video.slash")
                                    .foregroundStyle(Bauspiel.Palette.ink)
                            }
                    }
                }
                .frame(width: diameter, height: diameter)
                .overlay(Circle().strokeBorder(Bauspiel.Palette.ink, lineWidth: isDragging ? 3 : Bauspiel.Line.field))
                .scaleEffect(isDragging && !reduceMotion ? 1.04 : 1)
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
                .animation(Bauspiel.Motion.quick, value: diameter)
                .animation(reduceMotion ? nil : Bauspiel.Motion.release, value: isDragging)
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

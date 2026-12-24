import CoreVideo
import DictationCore
import Foundation

/// Extracts mouth geometry (`opening`, `width`) and an upright, unmirrored
/// 18x14 greyscale mouth crop for the largest face in a camera pixel buffer.
///
/// Backed by the proven `VisionFaceFinder` + `MouthMatcherCutter` in
/// `VisionFaceCuts.swift` (one shared copy with the offline Job 2 proof).
/// Returning `nil` marks the frame `.unseen`. The camera capture calls this
/// synchronously on its background serial queue as frames arrive; frames that
/// are not ready when dictation ends are discarded without blocking.
public protocol LipFaceFinding: Sendable {
    /// Extracts one `LipPicture` (`seen == true`, `mouthPixels.count == 252`)
    /// from an upright, unmirrored BGRA pixel buffer, or `nil` when no face
    /// is found. Must never write to disk or retain the pixel buffer.
    func findLips(in pixelBuffer: CVPixelBuffer) -> LipPicture?
}

extension MouthMatcherFrame {
    /// Converts the proven 18x14 greyscale mouth cut and normalized mouth
    /// geometry into `DictationCore.LipPicture`.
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

extension VisionFaceFinder: LipFaceFinding {
    public func findLips(in pixelBuffer: CVPixelBuffer) -> LipPicture? {
        guard let frame = try? processPixelBuffer(
            pixelBuffer,
            orientation: .up,
            timestampSeconds: 0,
            includeReaderCuts: false
        ) else {
            return nil
        }
        return frame.mouth18x14?.lipPicture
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

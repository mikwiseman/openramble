#if os(macOS)
import DictationCore
import Foundation
import ORE

/// Whether the mouth in the picture is that of the voice (`EnglishMouthGuard`), from the
/// small file that was taught it. The file names the camera's model it belongs to.
public final class OreEnglishGuard: EnglishMouthGuard, @unchecked Sendable {
    /// Read only once it is open: every score has its own room.
    private let model: OpaquePointer
    public let border: Float

    public init?(file: URL, eyesSHA256: Data) {
        guard eyesSHA256.count == 32 else { return nil }
        let opened = eyesSHA256.withUnsafeBytes { digest in
            file.withUnsafeFileSystemRepresentation { path in
                path.flatMap { ore_guard_open($0, digest.bindMemory(to: UInt8.self).baseAddress, nil) }
            }
        }
        guard let opened else { return nil }
        (model, border) = (opened, ore_guard_border(opened))
    }

    deinit { ore_guard_close(model) }

    public func score(sound: EncoderTapFrames, mouth: [Float], face: [UInt8]) -> Float? {
        guard sound.dim == Int(ORE_GUARD_SOUND_DIM), sound.frameCount == face.count, !face.isEmpty,
              sound.frames.count == face.count * sound.dim,
              mouth.count == face.count * Int(ORE_GUARD_MOUTH_DIM) else { return nil }
        let steps = Int32(face.count)
        let score = ore_guard_score(model, nil, sound.frames, steps, mouth, face, steps, nil)
        return score.isFinite ? score : nil
    }
}
#endif

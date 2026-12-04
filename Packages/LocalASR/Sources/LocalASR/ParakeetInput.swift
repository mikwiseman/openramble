import DictationCore
import Foundation

/// What the Parakeet engine takes: the clip's sample rate and the one model
/// file in an installed revision.
public enum ParakeetInput {
    /// Sample rate the engine requires. The recorder already produces this, so
    /// nothing resamples on the way in.
    public static let sampleRate = 16_000

    /// The single GGUF in a prepared revision directory.
    ///
    /// Fails loudly on none and on more than one. A directory holding two
    /// models is an installer bug, and picking one of them arbitrarily would
    /// turn that bug into a mysterious quality complaint months later.
    static func modelFile(in directory: URL) throws -> URL {
        let candidates: [URL]
        do {
            candidates = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ).filter { $0.pathExtension.lowercased() == "gguf" }
        } catch {
            throw ASREngineError.modelsUnavailable("the model directory is unreadable")
        }
        switch candidates.count {
        case 1:
            return candidates[0]
        case 0:
            throw ASREngineError.modelsUnavailable("no model file in the installed revision")
        default:
            throw ASREngineError.modelsUnavailable(
                "the installed revision holds \(candidates.count) model files"
            )
        }
    }
}

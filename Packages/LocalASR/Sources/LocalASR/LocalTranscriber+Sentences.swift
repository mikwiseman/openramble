import DictationCore
import Foundation

/// Voice 5.1 as a judge of whole sentences (`SentenceTeam`).
extension LocalTranscriber {
    /// The ear as it heard run `run`, with or without Voice Lock as that run was. Nil
    /// when the engine has heard something else since.
    public nonisolated func ear(run: UInt64) async -> SentenceListeners.Ear? {
        guard let heard = await lipJointContext(run: run, seconds: nil, shouldAbort: { false }) else { return nil }
        return { sentences in
            await withCheckedContinuation { answer in
                DispatchQueue.global(qos: .userInitiated).async { answer.resume(returning: heard.chances(of: sentences)) }
            }
        }
    }

    /// The take heard without Voice Lock, and the ear that heard it so.
    public func openReading(of samples: [Float]) async -> (text: String, ear: SentenceListeners.Ear)? {
        guard let heard = try? await transcribeTimed(samples: samples, shouldYield: { Task.isCancelled }),
              let run = heard.engineRun, let ear = await ear(run: run) else { return nil }
        return (heard.text, ear)
    }
}

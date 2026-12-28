import Foundation

/// A private, optional veto after the locked audio and the original camera
/// guard have both said yes. The two scores use one mouth and one model.
/// No threshold here can open a denied take.
public struct WhisperSeparation: Sendable {
    public typealias Encode = @Sendable (
        _ owner: [Float], _ residual: [Float]
    ) async -> (owner: EncoderTapFrames, residual: EncoderTapFrames)?

    let strict: Bool
    private let encode: Encode
    public let isCurrent: @Sendable () -> Bool

    public init(strict: Bool, isCurrent: @escaping @Sendable () -> Bool = { true }, encode: @escaping Encode) {
        self.strict = strict
        self.isCurrent = isCurrent
        self.encode = encode
    }

    static func agrees(owner: Float, residual: Float, strict: Bool) -> Bool {
        // ORGUARD returns zero when the relevant speech weight is insufficient.
        owner.isFinite && residual.isFinite && residual != 0 && owner >= 0.95
            && owner > residual && (!strict || residual < 0.95)
    }

    func permits(
        samples: [Float], mixed: [Float], session: DictationSessionID,
        pictures: EnglishMouth, judge: any EnglishMouthGuard,
        frameCount: Int, valid: @Sendable () async -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, isCurrent(), pictures.session == session, judge.border == 0.95,
              pictures.faceSteps >= EnglishEyesRule.minimumFaceSteps,
              frameCount >= EnglishEyesRule.minimumFaceSteps,
              samples.count == mixed.count, !samples.isEmpty, samples.count <= SecondEarSource.longestTake,
              HalfCleaned.share == 0.5, await valid() else { return false }
        // The mixed input is unlevelled, half recorded and half projected
        // cleaner output. Subtract the very same recording to recover each side.
        var owner = [Float](repeating: 0, count: samples.count)
        var residual = owner
        var kept = 0.0, rejected = 0.0
        for i in samples.indices {
            if i.isMultiple(of: 4_096), Task.isCancelled { return false }
            owner[i] = 2 * mixed[i] - samples[i]
            residual[i] = samples[i] - owner[i]
            guard abs(samples[i]) <= 1, abs(owner[i]) <= 1, abs(residual[i]) <= 1 else { return false }
            kept += Double(owner[i]) * Double(owner[i])
            rejected += Double(residual[i]) * Double(residual[i])
        }
        guard min(kept, rejected) > 1e-12, !Task.isCancelled, await valid(),
              let pair = await encode(owner, residual), !Task.isCancelled, isCurrent(), await valid(),
              pair.owner.frameCount == frameCount, pair.residual.frameCount == frameCount,
              let a = pictures.score(by: judge, session: session, sound: pair.owner), a >= judge.border,
              let b = pictures.score(by: judge, session: session, sound: pair.residual),
              Self.agrees(owner: a, residual: b, strict: strict), !Task.isCancelled else { return false }
        return await valid()
    }
}

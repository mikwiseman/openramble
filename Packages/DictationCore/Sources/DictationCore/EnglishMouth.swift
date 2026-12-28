import Foundation

/// ORGUARD1 consumes Voice 5.1's plain, locked final layer and the *same*
/// camera's half-layer inputs. The Lock's four likeness numbers are not sound.
public protocol EnglishMouthGuard: Sendable {
    /// From here on the mouth is that of the voice (`EnglishEyesRule`). Part of its file.
    var border: Float { get }
    /// How well the two go together, or nothing where that can't be said.
    func score(sound: EncoderTapFrames, mouth: [Float], face: [UInt8]) -> Float?
}

/// The two views of one guarded film, before and after Voice 5.1's time blocks.
/// A row of pictures is 40 ms, a row of halfInput is 80 ms. No raw crops.
public struct EnglishMouth: Sendable {
    public let session: DictationSessionID
    /// The guard and the helper can use different models for the same camera frames.
    public let eyesSHA256: Data
    public let pictureSHA256: Data
    public let pictures: [Float]
    public let seen: [UInt8]
    let halfInput: [Float]
    let firstStep: Int

    init?(
        session: DictationSessionID, eyesSHA256: Data?, pictures: [Float],
        seen: [UInt8], halfInput: [Float], firstStep: Int, live: Bool = false,
        pictureSHA256: Data? = nil
    ) {
        guard let eyesSHA256, eyesSHA256.count == 32,
              (pictureSHA256 ?? eyesSHA256).count == 32,
              seen.contains(1), seen.allSatisfy({ $0 <= 1 }),
              pictures.count == seen.count * 256, pictures.allSatisfy(\.isFinite),
              halfInput.count.isMultiple(of: 512), halfInput.allSatisfy(\.isFinite),
              halfInput.count / 512 <= (seen.count + 1) / 2,
              live || halfInput.count / 512 == (seen.count + 1) / 2,
              (-16_000...16_000).contains(firstStep) else { return nil }
        self.session = session
        self.eyesSHA256 = eyesSHA256
        self.pictureSHA256 = pictureSHA256 ?? eyesSHA256
        self.pictures = pictures
        self.seen = seen
        self.halfInput = halfInput
        self.firstStep = firstStep
    }

    /// The engine rounds the *centre* of each step, including a cut mid-step.
    /// Keep the full film so the helper's temporal filters see across the seam.
    func offset(for sample: Int) -> Int? {
        let start = sample - firstStep * 1_280
        guard start >= 0, start < seen.count * 640 else { return nil }
        return start
    }

    var faceSteps: Int {
        stride(from: 0, to: seen.count, by: 2).count {
            seen[$0] == 1 || ($0 + 1 < seen.count && seen[$0 + 1] == 1)
        }
    }

    /// Nothing with less than a second of a face.
    func score(by judge: any EnglishMouthGuard, session: DictationSessionID, sound: EncoderTapFrames) -> Float? {
        guard self.session == session, sound.dim == 1024, sound.frameCount > 0,
              sound.frames.count == sound.frameCount * 1024, sound.frames.allSatisfy(\.isFinite) else { return nil }
        let lo = max(0, -firstStep), from = max(0, firstStep)
        let count = min(sound.frameCount - from, halfInput.count / 512 - lo)
        guard count > 0 else { return nil }
        let face = (lo..<(lo + count)).map { step -> UInt8 in
            let next = 2 * step + 1
            let isSeen = seen[2 * step] == 1 || (next < seen.count && seen[next] == 1)
            return isSeen ? 1 : 0
        }
        guard face.count(where: { $0 != 0 }) >= EnglishEyesRule.minimumFaceSteps else { return nil }
        let aligned = EncoderTapFrames(
            frames: Array(sound.frames[from * 1024..<(from + count) * 1024]), frameCount: count, dim: 1024
        )
        return judge.score(
            sound: aligned, mouth: Array(halfInput[lo * 512..<(lo + count) * 512]), face: face
        )
    }
}

/// Optional ports of an English take. The host opens the pair of files for the
/// active camera model, and reads on its existing, serial Scribe queue.
public struct EnglishEyesSource: Sendable {
    public typealias Open = @Sendable (Data) async -> (any EnglishMouthGuard)?
    public typealias Read = @Sendable (
        _ samples: [Float], _ first: String, _ voice: LeadingEarSource.Voice,
        _ pictures: EnglishMouth, _ sampleOffset: Int
    ) async -> String?

    let open: Open
    let read: Read
    /// How long the take waits for it, once the first recognizer is through.
    public var patience: Duration = .milliseconds(700)
    /// Private paired-reader trial. Require the speaker review preference as well.
    public var reviewsSilence = false
    /// Only the paired picture trial can provide another speaker-locked check.
    public var recheck: MixedMouthCheck?

    /// A host may offer a private trial, valid only while the same person,
    /// camera permission and installed files are still available. Nil by default.
    public typealias WhisperPermission = @MainActor @Sendable () -> Bool
    public var whisperPermission: WhisperPermission?
    /// Nil leaves the existing private profile unchanged. A configured
    /// comparison must succeed before a whisper can use the camera.
    public var whisperSeparation: WhisperSeparation?
    /// Separate opt-in for a nonempty locked helper after an explicitly empty
    /// first reading. Requires strict separation and the usual camera permission.
    public var refinesRecoveredWhispers = false

    public init(open: @escaping Open, read: @escaping Read) {
        self.open = open
        self.read = read
    }
}

/// A speculative tail is replaced at its recorded sample position. A new take,
/// a changed mix, a gap, or a failed tap must never borrow the old rows.
final class EnglishLockTrack: @unchecked Sendable {
    private struct Part {
        let start: Int
        let samples: [Float]
        let tap: EncoderTapFrames
    }
    private let lock = NSLock()
    private var parts: [Part] = []
    private var ended = false

    /// - Parameter other: whoever listens to that reading, too.
    func listen(to samples: [Float], from start: Int, beside other: FirstListen) -> FirstListen {
        var listen = other
        listen.lockedFrames = { [weak self] in self?.keep($0, samples: samples, from: start) }
        return listen
    }

    func keep(_ tap: EncoderTapFrames, samples: [Float], from start: Int) {
        lock.withLock {
            guard !ended, start >= 0 else { return }
            parts.removeAll { $0.start >= start }
            guard tap.dim == 1024, tap.frameCount > 0, tap.frameCount == tap.frames.count / 1024,
                  tap.frames.count.isMultiple(of: 1024), !samples.isEmpty,
                  abs(tap.frameCount - (samples.count + 639) / 1_280) <= 1 else { return }
            parts.append(Part(start: start, samples: samples, tap: tap))
        }
    }

    func sound(for samples: [Float]) -> EncoderTapFrames? {
        let parts = lock.withLock { self.parts }
        var rows: [Float] = []
        var end = 0
        for piece in parts {
            guard piece.start == end, end < samples.count else { return nil }
            end += piece.samples.count
            guard end <= samples.count, samples[piece.start..<end].elementsEqual(piece.samples) else { return nil }
            let step = (piece.start + 640) / 1_280
            guard step * 1024 <= rows.count else { return nil }
            rows.removeLast(rows.count - step * 1024)
            rows.append(contentsOf: piece.tap.frames)
        }
        // A pause decode can be the final first reading. Use only the
        // recorded rows it actually produced, never fill a speech gap.
        guard !rows.isEmpty, SpeechSegmenter.postCutPeak(in: samples, after: end)
                < SpeechSegmenter.Parameters.defaultSpeechPeak else { return nil }
        return EncoderTapFrames(frames: rows, frameCount: rows.count / 1024, dim: 1024)
    }

    func end() { lock.withLock { ended = true; parts.removeAll() } }
}

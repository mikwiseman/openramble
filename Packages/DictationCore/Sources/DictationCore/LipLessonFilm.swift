import Foundation

/// The camera of a dictation that teaches the lips (`LipSitting`): it does what the camera behind
/// it does, and what that saw is handed on once more when the key comes up.
///
/// So a lesson needs no camera of its own and no other light, and the dictation doesn't know of
/// it. A take that is cancelled hands on nothing.
public struct LipLessonCamera: LipCameraCapturing {
    public typealias Keep = @Sendable (DictationSessionID, LipCutTakeSnapshot) -> Void

    private let camera: any LipCameraCapturing
    private let keep: Keep

    public init(_ camera: any LipCameraCapturing, keep: @escaping Keep) {
        (self.camera, self.keep) = (camera, keep)
    }

    public var isTheMacsOwn: Bool { camera.isTheMacsOwn }

    public func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
        await camera.startCapture(session: session, audioStartTimestamp: audioStartTimestamp).map { Take(take: $0, keep: keep) }
    }

    public func cancelAll() { camera.cancelAll() }

    private struct Take: LipCameraTake {
        let take: any LipCameraTake
        let keep: Keep

        var sessionID: DictationSessionID { take.sessionID }
        var cuts: AsyncStream<LipCutFrame> { take.cuts }

        func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
            let seen = await take.finish(audioEndTimestamp: audioEndTimestamp)
            keep(sessionID, seen)
            return seen
        }

        func cancel() async { await take.cancel() }
    }
}

/// The film of one line that was read for a lesson of the lips.
public struct LipLessonFilm: Sendable, Equatable {
    /// How much of the line the mouth has to be seen for. What isn't seen teaches the words
    /// that people like, and not their lips.
    static let mostlySeen = 0.9

    /// From the first picture of the face on, as the reader has it.
    public let crops: LipCropSequence
    /// The pictures from the first word to the last.
    public let said: Range<Int>

    /// Nil where the camera didn't have this one face in the picture nearly all along.
    /// - Parameters:
    ///   - seconds: how long the sound is.
    ///   - words: when they were said in it. Without them the whole sound counts.
    public init?(_ take: LipCutTakeSnapshot, lasting seconds: Double, words: [WordTimestamp]) {
        let film = LipFilm(take), fps = LipCropSequence.targetFPS
        let start = LipReadingCoordinator.startOfSound(in: film.snapshot, lasting: seconds)
        guard seconds > 0, seconds <= LipReadingPolicy.longestTakeSeconds,
              case let .success(crops) = film.crops(ofSoundFrom: start, lasting: seconds) else { return nil }
        let from = words.map(\.start).min() ?? 0, to = min(words.map(\.end).max() ?? seconds, seconds)
        func picture(_ time: Double) -> Int { Int(((start + time - crops.firstFrameTimestamp) * fps).rounded()) }
        // A camera that stopped before the sound did shows nothing of a word that came later.
        let first = max(0, picture(from)), last = min(crops.frameCount, picture(to))
        guard first < last else { return nil }
        let said = first..<last, seen = crops.faceSeen[said].count { $0 }
        guard Double(seen) >= Self.mostlySeen * (to - from) * fps else { return nil }
        (self.crops, self.said) = (crops, said)
    }
}

extension FinishedTake {
    /// Whether Voice Lock is sure that these are the person's words, so that their lips may be learned from them.
    ///
    /// Not what waited for a click or was put in later, not what the Lock couldn't compare, and nothing of
    /// which only a part is there. Whose face was in the picture the voice doesn't know (`LipWitness`).
    ///
    /// Nor what the ear didn't hear like that: words that the lips brought would teach them their own mistakes.
    public var mayTeachLips: Bool {
        !isOtherVoice && holdReason == nil && !voiceWasRefused && !leftOutByLock && !lockCouldNotCheck && !isLate && hasWholeAudio
            && (duration ?? .infinity) <= LipReadingPolicy.longestTakeSeconds
            && LipTeam.agreement(text, words.map(\.text).joined(separator: " ")) >= Self.heardLikeThat
    }

    /// A comma, a capital or a word from the dictionary may differ. Another sentence may not.
    private static let heardLikeThat = 0.8
}

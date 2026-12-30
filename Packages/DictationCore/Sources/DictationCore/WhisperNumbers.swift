import Foundation

/// Why a whisper ended without words, or what the whisper lesson made of a piece of it, for
/// the local journal. Numbers and a few fixed names, never a word and never a sound.
public struct WhisperNumbers: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable {
        /// Voice Lock left a take blank: there were words that didn't go in at once, or there were none.
        case offered, blank
        /// The lesson took a piece, or this is why it didn't.
        case counted, tooShort, tooQuiet, tooNoisy, anotherVoice, notAWhisper

        public init(_ rejection: VoiceLockEnrollmentRejection?) {
            self = switch rejection {
            case nil: .counted
            case .tooShort: .tooShort
            case .tooQuiet: .tooQuiet
            case .tooNoisy: .tooNoisy
            case .anotherVoice: .anotherVoice
            case .notAWhisper: .notAWhisper
            }
        }
    }

    /// What the answer of the network for the three microphones led to (`TwoReaders`).
    public enum Route: String, Codable, Sendable {
        case notAsked, first, second, nobody, blank
    }

    public let outcome: Outcome
    public var route: Route?
    /// How sure that network was of a whisper, of nobody, and of nobody else in the room, in percent.
    public var whisperPercent: Int?
    public var nobodyPercent: Int?
    public var alonePercent: Int?
    /// How much of the loud sound it took for the person's, in dB. 0 is all of it.
    public var keptDB: Int?
    /// How much of a pitch the sound has, in percent. A whisper has little.
    public var pitchPercent: Int?
    /// How far the breath rises over the room, in dB.
    public var breathRiseDB: Int?
    /// How loud its low sound was, and that of the voice lesson, in dBFS.
    public var lowSoundDBFS: Int?
    public var lessonLowSoundDBFS: Int?
    /// How like the taught voice, in percent.
    public var likenessPercent: Int?

    /// A take that Voice Lock left blank.
    public init(wasOffered: Bool, route: Route?, aim: AimSigns?, signs: VoiceLockWhisperSigns?) {
        outcome = wasOffered ? .offered : .blank
        self.route = route
        if let aim {
            whisperPercent = Self.whole(aim.whisper * 100)
            nobodyPercent = Self.whole(aim.nobody * 100)
            alonePercent = Self.whole((aim.whisperAlone + aim.voiceAlone) * 100)
            keptDB = Self.whole(aim.kept)
        }
        note(signs)
    }

    /// A piece of the whisper lesson of a person whose voice is `spoken`.
    public init(
        lesson rejection: VoiceLockEnrollmentRejection?, signs: VoiceLockWhisperSigns?, spoken: VoiceLockProfile,
        embedding: [Float]? = nil
    ) {
        outcome = Outcome(rejection)
        lessonLowSoundDBFS = (spoken.mark(in: .anchorClean) ?? spoken.effectivePrototypes.first).flatMap { Self.whole($0.rmsDBFS) }
        if let embedding, let anchor = spoken.anchorEmbedding, anchor.count == embedding.count {
            likenessPercent = Self.whole(Double(SpeakerClustering.cosineSimilarity(anchor, embedding)) * 100)
        }
        note(signs)
    }

    private mutating func note(_ signs: VoiceLockWhisperSigns?) {
        guard let signs else { return }
        pitchPercent = signs.pitch.flatMap { Self.whole($0 * 100) }
        breathRiseDB = Self.whole(signs.breathRiseDB)
        lowSoundDBFS = Self.whole(signs.voiceBandDBFS)
    }

    private static func whole(_ value: Double) -> Int? {
        value.isFinite && abs(value) < 10_000 ? Int(value.rounded()) : nil
    }
}

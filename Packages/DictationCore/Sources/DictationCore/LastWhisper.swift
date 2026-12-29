import Foundation

/// The voice of what was whispered to this Mac last, for somebody who taught Ramble none.
///
/// Beside loud colleagues the English model writes down whoever it hears. Where it knows one
/// voice it follows that one, and the aimed microphones say whether somebody whispered right
/// here. So the last whisper leads it through the next, and nobody has to teach anything.
///
/// It only leads. No word waits or is left out because of it, so a colleague who whispered
/// here in between costs the person nothing they had before. It is a row of numbers in memory:
/// never written down, and gone when Ramble quits.
public struct LastWhisper: Sendable, Equatable {
    /// Nil until enough was whispered.
    public private(set) var voice: [Float]?
    /// Whispers too short to lead, as one (`WhisperFromTake.shortest`).
    private var short: Piece?

    private struct Piece: Sendable, Equatable {
        let voice: [Float], stats: VoiceLockAudioStats
    }

    /// So much of a take is enough to know its voice, and more would only cost power.
    public static let longest: TimeInterval = 15

    public init() {}

    /// A take that was aimed and whispered.
    public mutating func heard(_ voice: [Float], stats: VoiceLockAudioStats) {
        guard voice.count == VoiceLockGate.embeddingDimension, WhisperFromTake.isAPiece(stats) else { return }
        var piece = Piece(voice: voice, stats: stats)
        if !WhisperFromTake.isEnough(stats), let short,
           let both = WhisperFromTake.joined((short.voice, short.stats), (voice, stats)) {
            piece = Piece(voice: both.embedding, stats: both.stats)
        }
        guard WhisperFromTake.isEnough(piece.stats) else { return short = piece }
        (self.voice, short) = (piece.voice, nil)
    }
}

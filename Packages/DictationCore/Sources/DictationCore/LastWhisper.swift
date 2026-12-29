import Foundation

/// The voice of what was whispered to this Mac last, for somebody who taught Ramble none.
///
/// Beside loud colleagues the English model writes down whoever it hears. Where it knows one
/// voice it follows that one, and the aimed microphones say whether somebody whispered right
/// here. So the last whisper leads it through the next, and before the first one there is
/// what all whispers have in common (`AverageWhisper`). Nobody has to teach anything.
///
/// It only leads. Whisper by whisper it is learned where the person was the loudest here, and
/// the average leads only where they weren't: elsewhere it has nothing to win. A reading that it
/// made much shorter doesn't count (`LipTeam.heardFromSomebodyNew`), and nothing waits for a
/// click. It is a row of numbers in memory: never written down, and gone when Ramble quits.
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

    /// The network had to take away no more than this of the loud part, in decibels, so the
    /// person was the loudest one here. Beside louder colleagues some of them stays in it.
    static let clearest: Double = -1

    /// Whether a whisper surely is the voice of whoever sits here, and may lead the next one.
    public static func mayLearn(from signs: AimSigns) -> Bool { signs.isWhisper && isClear(signs) }

    /// Whether whoever sits here was the loudest.
    public static func isClear(_ signs: AimSigns) -> Bool { signs.kept >= clearest }

    /// Whom the English model follows through a whisper.
    public func leader(isClear: Bool) -> [Float]? { voice ?? (isClear ? nil : AverageWhisper.voice) }

    public init() {}

    /// A take that was aimed and whispered (`mayLearn`).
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

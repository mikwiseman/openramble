import Foundation

/// How loud a sound must be to count as speech, found while listening.
///
/// The limits of the app were measured on ordinary voices, and a whisper stays
/// under them: no breath is found in it, so no words appear while it is
/// spoken, and the watch takes it for silence. The limit therefore comes down
/// to a twelfth of the loudest sound of the take, but never into the room: it
/// stays two and a half times above the quietest sound of late.
///
/// Measured on 100 ms peaks of speech: of a whisper that peaks at 0.075 the
/// ordinary limit misses 41% and this one 2%, of one at 0.025 96% and 11%. A
/// take with an ordinary voice in it, peaks near 0.25, keeps the ordinary limit.
///
/// In a meeting somebody loud beside the Mac says nothing about how loud the
/// others are: there only the room counts.
public struct QuietVoice: Sendable, Equatable {
    /// The limit for an ordinary voice.
    public let ordinary: Float
    /// Never lower than this: under it is only the hiss of a microphone.
    public let faintest: Float
    /// Whether all speech is one person's.
    public let oneVoice: Bool
    private var loudest: Float = 0
    private var room: Float?

    public init(ordinary: Float, faintest: Float, oneVoice: Bool = true) {
        self.ordinary = ordinary
        self.faintest = faintest
        self.oneVoice = oneVoice
    }

    /// Hears a sound that lasted `seconds`, and gives the limit from here on.
    public mutating func limit(hearing level: Float, for seconds: Double) -> Float {
        if oneVoice { loudest = max(loudest, level) }
        // Digital silence is a microphone that has not started, not a room.
        // The room may grow louder: half a decibel a second, so that a long
        // sentence without a pause is not taken for one.
        if level > 1e-5 { room = min(level, (room ?? level) * Float(pow(10, seconds / 40))) }
        return min(ordinary, max(faintest, loudest / 12, (room ?? 0) * 2.5))
    }
}

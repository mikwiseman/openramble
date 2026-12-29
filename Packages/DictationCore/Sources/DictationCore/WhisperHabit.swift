import Foundation

/// Whether the person whispers to this Mac these days, or speaks beside others, so that the
/// next take is worth the three microphones. They have their price: a take that has to ask
/// for them begins a moment later, and meanwhile every other program hears the MacBook
/// quietly. Whoever speaks aloud in a quiet room has the ordinary microphone and pays nothing.
///
/// The last takes that say anything decide about the next one.
public struct WhisperHabit: Sendable, Equatable {
    public private(set) var isWhispering: Bool
    /// Others spoke while the person did. One microphone then loses the person's words and
    /// writes others': beside louder colleagues, on 45 new people, it had 21.3 wrong of 100
    /// and the three, aimed, 6.6.
    private var isBesideOthers = false
    private var spokenInARow = 0, aloneInARow = 0

    public var isWorthAiming: Bool { isWhispering || isBesideOthers }

    /// A take of one microphone, given to the network three times over. It was made for
    /// three, but a whisper has no pitch in one either: it finds most of them, unless others
    /// are louder, and hardly ever takes a voice for one. Where it does, a few takes begin
    /// a moment later, and no word is lost.
    static let fromOneMicrophone = 0.1
    /// Some whispers have a little voice in them. One of those doesn't end it.
    static let spokenEnds = 2
    /// Colleagues pause, too. One take without them doesn't make the room quiet.
    static let aloneEnds = 2
    /// A breath or a cough looks like a whisper, and an hour with other people says little
    /// about the next sentence.
    static let telling: ClosedRange<TimeInterval> = 1...300

    public init(isWhispering: Bool = false) { self.isWhispering = isWhispering }

    /// Whether a take of this length says anything about the next one.
    public static func learns(from length: TimeInterval) -> Bool { telling.contains(length) }

    /// `signs` of a take, one for each of its pieces.
    public mutating func heard(_ signs: [AimSigns], fromOneMicrophone: Bool = false) {
        if signs.contains(where: { $0.whisper >= (fromOneMicrophone ? Self.fromOneMicrophone : AimSigns.whisperFrom) }) {
            (isWhispering, spokenInARow) = (true, 0)
        } else if signs.contains(where: { $0.voiceBeside + $0.voiceAlone >= 0.5 }) {
            spokenInARow += 1
            if spokenInARow >= Self.spokenEnds { isWhispering = false }
        }
        if signs.contains(where: { $0.voiceBeside >= 0.5 }) {
            (isBesideOthers, aloneInARow) = (true, 0)
        } else if signs.contains(where: \.isAlone) {
            aloneInARow += 1
            if aloneInARow >= Self.aloneEnds { isBesideOthers = false }
        }
    }

    /// The person is about to whisper, because Ramble has just asked them to.
    public mutating func expect() { (isWhispering, spokenInARow) = (true, 0) }
}

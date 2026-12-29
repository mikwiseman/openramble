import Foundation

/// A take that lost the person's own words, although the camera saw them say something.
///
/// Beside others the small network doesn't notice every whisper, least of all with one
/// microphone. Then nobody asks the lips, and Voice Lock leaves nothing, or what a colleague
/// said. The same happens to somebody who speaks aloud beside a louder one.
///
/// So where others are in the room and the voice isn't surely the person's, their lips are
/// compared with what was heard. If the two have nothing in common, and the lips are sure or
/// another reading bears them out, the take is decided like a whisper that was noticed.
/// It takes a mouth that is known to be the person's (`KnownMouth`). A mouth that is still
/// is never sure (`OnlyLips`), so whoever listens to others gets none of their words.
///
/// Counted on practice films alone (`research/lip-team-2026-12`, "Whispers that nobody noticed").
enum SeenSpeaking {
    /// From here on Voice Lock surely heard the person, and nobody asks. In 335 takes
    /// spoken aloud the lips never knew it better there.
    static let surelyTheirs = 0.3
    /// So much less than for a whisper somebody waits for their lips who has words already.
    static let sooner: Duration = .seconds(1)

    /// So sure the lips have to be where no ear bears them out. A still mouth never came near
    /// it (`OnlyLips`, which types nothing without a click, asks for more).
    static let leastSureness = -0.4

    static func isPossible(_ signs: AimSigns, firstWords: Int) -> Bool {
        !signs.isWhisper && !signs.isAlone && !signs.isNobody(firstWords: firstWords)
    }

    /// Whether what was heard isn't what the mouth said.
    static func isLost(_ heard: String, lips: String) -> Bool {
        LipTeam.letters(lips).count >= KnownMouth.fewestLetters && LipTeam.agreement(heard, lips) < KnownMouth.agrees
    }

    /// Whether the lips said something at all.
    static func isBorneOut(_ lips: LipReading, by readings: [String]) -> Bool {
        lips.sureness >= leastSureness && LipTeam.words(lips.sentence).count >= OnlyLips.fewestWords
            || readings.contains { LipTeam.agreement($0, lips.sentence) >= KnownMouth.agrees }
    }
}

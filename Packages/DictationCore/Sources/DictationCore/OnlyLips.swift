import Foundation

/// A dictation without a sound: what only the lips said.
///
/// An experiment, only for who tries new things early, and in English only. It is asked where a take would end
/// without a word, also beside colleagues whom Voice Lock left out. Its sentence is a guess:
/// it waits for a click, always, and nothing learns from it.
///
/// `LipReading.sureness` tells whether anybody spoke at all. On films the reader was never
/// surer than -0.5 of a mouth that was closed or didn't move, and mostly over -0.35 of one
/// that talked. It says less about the words (`research/lip-team-2026-12`, "Without a sound").
enum OnlyLips {
    /// The surer half of all sentences.
    static let leastSureness = -0.32
    /// One or two words are found in any mouth that moves.
    static let fewestWords = 3
    /// No ear fills a gap here, so the face has to be there nearly all the time.
    static let mostlySeen = 0.8
    /// Nothing else is waited for. The next dictation ends it.
    static let patience: Duration = .seconds(6)

    static func isSure(_ said: LipReading) -> Bool {
        said.sureness >= leastSureness && said.sentence.split(whereSeparator: \.isWhitespace).count >= fewestWords
    }
}

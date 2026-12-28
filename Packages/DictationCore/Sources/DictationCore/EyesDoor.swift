import Foundation

/// When a take is one for the lips.
///
/// The recognizer's first reading is always the plain one. A second one, of the
/// half cleaned take and with what the camera saw of the mouth, is for English
/// takes in which the owner is hard to hear: where the Lock finds little of him
/// in the loudest part of the sound (`isOpen`), or somebody else speaks as well
/// (`VoiceCleaning.shouldClean`).
///
/// **The numbers were chosen on practice takes.** Another number is another rule.
public enum EyesDoor {
    /// The loudest fifth of the take counts.
    private static let quiet = 0.8
    /// Open below this.
    static let limit: Float = 0.33

    /// How like the owner the loudest fifth of a take is, over windows of 1.6 s.
    ///
    /// - Parameters:
    ///   - rows: the Lock's four numbers for every 80 ms: likeness near and wide,
    ///     loudness, voice.
    ///   - spoken: the wide likeness to the owner's spoken mark alone, for every
    ///     80 ms, where the rows were made with several marks.
    public static func score(rows: [Float], spoken: [Float]? = nil) -> Float? {
        guard rows.count.isMultiple(of: 4), spoken.map({ $0.count == rows.count / 4 }) ?? true else { return nil }
        var steps: [(likeness: Double, loudness: Double)] = []
        for step in 0..<rows.count / 4 {
            let likeness = Double(spoken?[step] ?? rows[4 * step + 1]), loudness = Double(rows[4 * step + 2])
            if likeness.isFinite, loudness.isFinite { steps.append((likeness, loudness)) }
        }
        guard let border = quantile(quiet, of: steps.map { $0.loudness }) else { return nil }
        let loud = steps.filter { $0.loudness >= border }
        let sum = loud.reduce(0.0) { $0 + $1.likeness }
        return Float(sum / Double(loud.count))
    }

    /// Whether the owner is hard to hear in a take with this score.
    public static func isOpen(_ score: Float?) -> Bool { score.map { $0 < limit } ?? false }

    /// The value below which `share` of the others lie, between two of them where
    /// it falls there: the same number as the one the limit was chosen with.
    static func quantile(_ share: Double, of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), place = share * Double(sorted.count - 1)
        let below = Int(place), above = min(below + 1, sorted.count - 1)
        let part = place - Double(below), step = sorted[above] - sorted[below]
        return part >= 0.5 ? sorted[above] - (1 - part) * step : sorted[below] + part * step
    }

    // MARK: Words left out

    /// Whether the mouth in the pictures made the sound, by how well it goes with it
    /// (`EyesTakeSource.mouthMatch`). A voice can be far from its own sample, as on
    /// another microphone, and is no stranger's then.
    static func mouthSpoke(_ match: Double?, in pictures: EyesLearningCapture) -> Bool {
        guard let match else { return false }
        return match >= (pictures.syncFrames.contains { $0.width > 0 } ? 6 : 4.5)
    }

    // MARK: Language

    /// Whether a text is English: a quarter of its words, or half where there are
    /// three or fewer, are among the most common ones, and at most a fifth of its
    /// letters aren't Latin. An empty text isn't.
    public static func isEnglish(_ text: String) -> Bool {
        let text = text.replacing("\u{2019}", with: "'").replacing("\u{2018}", with: "'").lowercased()
        let marks = CharacterSet.punctuationCharacters.union(.symbols)
        let words = text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: marks) }.filter { !$0.isEmpty }
        let known = words.count(where: common.contains)
        guard !words.isEmpty, known * (words.count <= 3 ? 2 : 4) >= words.count else { return false }
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        return !letters.isEmpty && letters.count(where: { !isLatin($0) }) * 5 <= letters.count
    }

    private static func isLatin(_ letter: Unicode.Scalar) -> Bool {
        switch letter.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF: true
        default: false
        }
    }

    static let common: Set<String> = [
        "a", "about", "all", "am", "an", "and", "any", "are", "as", "at",
        "be", "because", "been", "but", "by", "can", "can't", "could", "did", "didn't",
        "do", "does", "don't", "for", "from", "get", "go", "going", "got", "had",
        "has", "have", "he", "her", "here", "him", "his", "how", "i", "i'm",
        "i've", "if", "in", "is", "isn't", "it", "it's", "its", "just", "know",
        "let's", "like", "may", "me", "might", "more", "must", "my", "no", "not",
        "now", "of", "oh", "ok", "okay", "on", "one", "or", "our", "out",
        "really", "said", "say", "see", "she", "should", "so", "some", "than", "that",
        "that's", "the", "their", "them", "then", "there", "there's", "these", "they", "they're",
        "think", "this", "those", "to", "two", "uh", "um", "up", "us", "very",
        "want", "was", "we", "we're", "we've", "well", "were", "what", "when", "where",
        "which", "who", "why", "will", "with", "won't", "would", "yeah", "yes", "you",
        "you're", "your",
    ]
}

import Foundation

/// What Whisper may write next.
struct WritingRules {
    let marks: Marks

    /// Pieces that stand for sounds and layout, not for speech: brackets, notes,
    /// quotes and dashes at the start of a word. OpenAI's own list for this vocabulary.
    static let notSpeech = [
        1, 2, 7, 8, 9, 10, 14, 25, 26, 27, 28, 29, 31, 58, 59, 60, 61, 62, 63, 90, 91, 92, 93, 359, 503, 522, 542,
        873, 893, 902, 918, 922, 931, 1350, 1853, 1982, 2460, 2627, 3246, 3253, 3268, 3536, 3846, 3961, 4183, 4667,
        6585, 6647, 7273, 9061, 9383, 10428, 10929, 11938, 12033, 12331, 12562, 13793, 14157, 14635, 15265, 15618,
        16553, 16604, 18362, 18956, 20075, 21675, 22520, 26130, 26161, 26435, 28279, 29464, 31650, 32302, 32470,
        36865, 42863, 47425, 49870, 50254,
    ]
    static let space = 220
    /// The first words start within one second.
    static let latestStart = 50

    /// Takes away the choices that are not allowed.
    /// - Parameter written: what this window has so far, without the opening.
    func apply(to scores: inout [Float], written: [Int]) {
        if written.isEmpty { forbid(&scores, [Self.space, marks.end]) }
        forbid(&scores, Self.notSpeech)
        forbid(&scores, [marks.transcribe, marks.translate, marks.start, marks.startOfPrompt])
        forbid(&scores, [marks.startOfModel, marks.noSpeech])

        // A time comes when all times together are likelier than any one word. mlx-whisper asks
        // this before the rules below, so in noise nothing at all may be left; see `Dice.pick`.
        let timeIsDue = logSumExp(scores[marks.times...]) > Double(scores[..<marks.times].max()!)

        forbid(&scores, [marks.noTimes])
        if let last = written.last, last >= marks.times {
            // Times come in pairs, the end of one sentence and the start of the next.
            // Only the very first and the very last stand alone.
            if written.count < 2 || written[written.count - 2] >= marks.times {
                forbid(&scores, marks.times..<scores.count)
            } else {
                forbid(&scores, 0..<marks.end)
            }
        }
        // OpenAI also forbids going back in time. mlx-whisper means to but does not
        // (it compares a place in the text with a number of a mark), so neither do we.
        if written.isEmpty { forbid(&scores, (marks.times + Self.latestStart + 1)..<scores.count) }
        if written.isEmpty || timeIsDue { forbid(&scores, 0..<marks.times) }
    }

    private func forbid(_ scores: inout [Float], _ tokens: some Sequence<Int>) {
        for token in tokens { scores[token] = -.infinity }
    }
}

/// Picks the next piece: the likeliest, or by chance when the likeliest led nowhere.
struct Dice {
    /// Always the same row of numbers, so that a piece heard twice gives the same text.
    private var state: UInt64 = 0

    /// Number 0, "!", when nothing is allowed. mlx-whisper writes it then as well.
    mutating func pick(from scores: [Float], temperature: Double) -> Int {
        guard temperature > 0 else { return scores.firstIndex(of: scores.max()!)! }
        let scaled = scores.map { $0 / Float(temperature) }, total = logSumExp(scaled[...])
        var left = Double(roll() >> 11) / Double(1 << 53), last = 0
        for (token, score) in scaled.enumerated() where score > -.infinity {
            left -= exp(Double(score) - total)
            last = token
            if left < 0 { break }
        }
        return last
    }

    /// SplitMix64.
    private mutating func roll() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// The logarithm of the sum of what `scores` are logarithms of.
func logSumExp(_ scores: ArraySlice<Float>) -> Double {
    guard let top = scores.max(), top > -.infinity else { return -.infinity }
    return Double(top) + log(scores.reduce(0.0) { $0 + exp(Double($1 - top)) })
}

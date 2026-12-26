import Foundation

/// Cuts a long dictation into pieces that the model and the teacher take whole.
public enum LessonCutter {
    /// The model takes 30 seconds at once. Lessons were tried with pieces of at most 20.
    static let longest = 20.0
    /// A pause is looked for in the later half of what fits.
    static let shortest = 10.0

    /// Where to cut. `speech` says for every frame how sure the model is that
    /// somebody speaks in it, 0 to 1. A cut lies in the middle of the longest
    /// quiet stretch it can reach, or at the quietest frame if there is none.
    public static func pieces(speech: [Float], frameSeconds: Double, quiet: Float) -> [Range<Int>] {
        let most = Int(longest / frameSeconds), least = Int(shortest / frameSeconds)
        var out: [Range<Int>] = [], from = 0
        while speech.count - from > most {
            let reach = (from + least)..<(from + most)
            var best = 0..<0, start = reach.lowerBound
            for i in reach.lowerBound...reach.upperBound where i == reach.upperBound || speech[i] >= quiet {
                if i - start > best.count { best = start..<i }
                start = i + 1
            }
            let cut = best.isEmpty
                ? reach.min { speech[$0] < speech[$1] } ?? reach.upperBound
                : (best.lowerBound + best.upperBound) / 2
            out.append(from..<cut)
            from = cut
        }
        if from < speech.count { out.append(from..<speech.count) }
        return out
    }
}

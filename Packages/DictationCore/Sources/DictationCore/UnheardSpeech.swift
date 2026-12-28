import Foundation

/// Where a take that was read in pieces has a long stretch as loud as its words and
/// not one word in it.
///
/// In a loud room a piece can come back without a sentence that is heard in the whole
/// take. Nobody would notice before it is pasted, so such a take is read whole once more.
/// Somebody else who talks while the person thinks is loud too and has no words either:
/// `LeadingEar.isPerson` tells the two apart.
enum UnheardSpeech {
    /// So long nobody says nothing in the middle of a dictation without it being quiet.
    static let shortest = 3.0
    /// So much quieter than the words, in decibels, it may be and still be speech.
    static let quieter: Float = 9
    private static let frame = 1_600

    /// - Parameter words: what was heard, by anybody, in any order.
    static func stretches(in samples: [Float], words: [ASRResult.Word]) -> [ClosedRange<Double>] {
        let gaps = gaps(in: words, until: Double(samples.count) / 16_000)
        guard !gaps.isEmpty else { return [] }
        let levels = stride(from: 0, to: samples.count - frame + 1, by: frame).map { start -> Float in
            let energy = samples[start..<start + frame].reduce(Float(0)) { $0 + $1 * $1 } / Float(frame)
            return 10 * log10(energy + 1e-10)
        }
        func level(_ stretches: [ClosedRange<Double>], within: Int = 0) -> Float? {
            let heard = stretches.flatMap { stretch -> ArraySlice<Float> in
                let start = max(0, Int(stretch.lowerBound * 10) + within)
                return levels[min(start, levels.count)..<max(min(start, levels.count), min(Int(stretch.upperBound * 10) + 1 - within, levels.count))]
            }.sorted()
            return heard.isEmpty ? nil : heard[heard.count / 2]
        }
        // Where nobody has heard a word there is nothing to compare with.
        guard let spoken = level(words.map { $0.start...max($0.start, $0.end) }) else { return gaps }
        return gaps.filter { gap in level([gap], within: 2).map { $0 >= spoken - quieter } ?? false }
    }

    static func gaps(in words: [ASRResult.Word], until end: Double) -> [ClosedRange<Double>] {
        var gaps: [ClosedRange<Double>] = [], heard = 0.0
        for word in words.sorted(by: { $0.start < $1.start }) + [.init(text: "", start: end, end: end)] {
            if word.start - heard >= shortest { gaps.append(heard...word.start) }
            heard = max(heard, word.end)
        }
        return gaps
    }
}

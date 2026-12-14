/// Phrase-level Voice Lock for a single, already recognized 16 kHz take.
/// A pause can separate speaker checks. It never splits a recognition request.
public enum VoiceLockPhrases {
    /// Split only after speech resumes, halfway across a sustained quiet stretch.
    /// No reliable pause means the existing whole-take check.
    public static func ranges(in samples: [Float]) -> [Range<Int>] {
        guard !samples.isEmpty else { return [] }
        let frame = 160 // 10 ms
        let minPause = 35 * frame
        var result: [Range<Int>] = []
        var start = 0
        var lastSound: Int?
        for offset in stride(from: 0, to: samples.count, by: frame) {
            let end = min(offset + frame, samples.count)
            guard samples[offset..<end].contains(where: {
                abs($0) >= SpeechSegmenter.Parameters.defaultNeuralVADFloor
            }) else { continue }
            if let previous = lastSound, offset - previous >= minPause {
                let cut = previous + (offset - previous) / 2
                result.append(start..<cut)
                start = cut
            }
            lastSound = end
        }
        result.append(start..<samples.count)
        return result
    }

    /// Keep the original order, including repeated words. Only a word entirely
    /// inside one rejected range can be removed. Missing evidence fails open.
    public static func keptIndices(
        words: [ASRResult.Word], ranges: [Range<Int>], decisions: [VoiceLockDecision]
    ) -> [Int] {
        guard !ranges.isEmpty, ranges.count == decisions.count, ranges.first?.lowerBound == 0,
              ranges.allSatisfy({ !$0.isEmpty }),
              zip(ranges, ranges.dropFirst()).allSatisfy({ $0.upperBound == $1.lowerBound })
        else { return Array(words.indices) }

        var part = 0
        var lastStart = 0.0
        return words.indices.filter { index in
            let word = words[index]
            guard word.start.isFinite, word.end.isFinite,
                  word.start >= lastStart, word.end > word.start else { return true }
            lastStart = word.start
            while part + 1 < ranges.count, word.start >= Double(ranges[part].upperBound) / 16000 {
                part += 1
            }
            return word.end > Double(ranges[part].upperBound) / 16000 || decisions[part].shouldKeep
        }
    }
}

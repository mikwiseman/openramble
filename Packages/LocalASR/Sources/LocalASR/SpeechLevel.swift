import Foundation

/// The 20 ms loudness of a piece and which of its frames are voiced.
///
/// The frames are the planner's (`LoudnessEnvelope`). A frame is voiced when
/// it stands 6 dB above the piece's floor, its 10th-percentile frame, as the
/// planner tells speech from silence. The floor is never taken below
/// −100 dBFS: a 16-bit file rounds its quietest passages to digital zero, and
/// with no lowest floor every rounding speck would count as speech.
struct Voicing {
    static let lowestFloor: Float = 1e-5
    let envelope: [Float]
    let threshold: Float

    init(_ samples: [Float]) {
        var meter = LoudnessEnvelope()
        for sample in samples { meter.push(sample) }
        envelope = meter.finish()
        let sorted = envelope.sorted()
        threshold = 2 * max(sorted.isEmpty ? 0 : sorted[sorted.count / 10], Self.lowestFloor)
    }

    /// The power mean of the voiced frames in `frames`, and how many there are.
    func level(of frames: Range<Int>) -> (level: Float, voiced: Int) {
        var power: Float = 0
        var voiced = 0
        for frame in frames where envelope[frame] > threshold {
            power += envelope[frame] * envelope[frame]
            voiced += 1
        }
        return (voiced == 0 ? 0 : (power / Float(voiced)).squareRoot(), voiced)
    }
}

/// Quiet speech, raised to a level the model reads well.
///
/// Parakeet hears level. Set to one speech level, the 200 frozen FLEURS clips
/// read about as well anywhere from −20 to −60 dBFS and lose words below it:
/// at −70 dBFS English errors go from 5.05% to 5.57% and Russian from 5.47% to
/// 6.54%, at −80 to 5.99% and 8.24% (research/level-2026-11). No clean clip of
/// the 1,422 is quieter than −68.5 dBFS, so the rule starts under −70 and none
/// of them changes. On the clips made 30 dB quieter, raising to −60, −50 or
/// −40 dBFS gave the fewest errors, and −50 the fewest of the two languages
/// together: English 13.47% to 9.03%, Russian 6.22% to 5.95%.
///
/// A piece with under 0.1 s of voiced frames holds no speech — silence, a
/// steady hum, a click — and is never raised: louder noise is only more for
/// the model to mistake for words.
enum QuietSpeech {
    /// −70 dBFS: speech quieter than this is raised.
    static let quietest: Float = 3.162_277_7e-4
    /// −50 dBFS: where it is raised to.
    static let target: Float = 3.162_277_7e-3
    /// +40 dB at most.
    static let largestGain: Float = 100
    /// 0.1 s of voiced frames, the planner's click rule.
    static let leastVoiced = 5

    /// What the piece is multiplied by: 1 unless its speech is quiet.
    static func gain(_ samples: [Float]) -> Float {
        let voicing = Voicing(samples)
        let speech = voicing.level(of: voicing.envelope.indices)
        guard speech.voiced >= leastVoiced, speech.level < quietest else { return 1 }
        return min(target / speech.level, largestGain)
    }

    static func raised(_ samples: [Float]) -> [Float] {
        let gain = gain(samples)
        return gain == 1 ? samples : samples.map { $0 * gain }
    }
}

/// The stretches between pauses inside one piece, brought to one level.
///
/// Two recordings joined in one piece lose words when the quieter one is in
/// another language: with a Russian and an English FLEURS utterance half a
/// second apart, the shipped model kept 61% of the English words. Levelled
/// here it keeps 84%, and on the alternating minute and ten minutes of the
/// scorecard 91% instead of 69% and 72%, with no Russian lost
/// (research/level-2026-11). The piece stays whole, so the model keeps its
/// long context: a pass of its own for every stretch kept 96% of the English
/// but read clean speech worse, from 5.05% to 6.02% errors.
///
/// A stretch is speech that no pause of 0.3 s or more interrupts and that holds
/// at least a second of voiced frames; anything shorter, a breath or a cough,
/// is no stretch and only rides the gain around it. A stretch more than 10 dB
/// under the loudest one is raised to it, by at most 40 dB. Within 10 dB
/// nothing changes: of the 1,422 clean clips, 3 hold stretches that far apart,
/// and at 6 dB 14 would. The gain holds over each stretch and slides across
/// each pause, so the engine hears no step.
enum StretchLevels {
    /// 0.3 s of unvoiced frames separate two stretches.
    static let pause = 15
    /// 1 s of voiced frames make a stretch.
    static let leastVoiced = 50
    /// 10 dB: a stretch closer than this to the loudest is left alone.
    static let spread: Float = 3.162_277_7
    /// +40 dB at most.
    static let largestGain: Float = 100

    struct Stretch: Equatable {
        let frames: Range<Int>
        let level: Float
    }

    /// The stretches of a piece, in order.
    static func stretches(_ voicing: Voicing) -> [Stretch] {
        var runs: [Range<Int>] = []
        for frame in voicing.envelope.indices where voicing.envelope[frame] > voicing.threshold {
            if let last = runs.last, frame - last.upperBound < pause {
                runs[runs.count - 1] = last.lowerBound..<frame + 1
            } else {
                runs.append(frame..<frame + 1)
            }
        }
        return runs.compactMap { run in
            let speech = voicing.level(of: run)
            return speech.voiced >= leastVoiced ? Stretch(frames: run, level: speech.level) : nil
        }
    }

    /// The gain of each stretch: the loudest one's level over its own when
    /// that is more than `spread`, otherwise 1.
    static func gains(_ stretches: [Stretch]) -> [Float] {
        guard let loudest = stretches.map(\.level).max() else { return [] }
        return stretches.map { loudest / $0.level > spread ? min(loudest / $0.level, largestGain) : 1 }
    }

    static func levelled(_ samples: [Float]) -> [Float] {
        let found = stretches(Voicing(samples))
        let gain = gains(found)
        guard gain.contains(where: { $0 != 1 }) else { return samples }
        let frame = PiecePlan.frame
        var out = samples
        for (index, stretch) in found.enumerated() {
            // From the end of the previous stretch, or the start of the piece,
            // to the end of this one: a slide across the pause, then a hold.
            let from = index == 0 ? 0 : min(found[index - 1].frames.upperBound * frame, samples.count)
            let start = min(stretch.frames.lowerBound * frame, samples.count)
            let end = index == found.count - 1 ? samples.count : min(stretch.frames.upperBound * frame, samples.count)
            let previous = index == 0 ? gain[0] : gain[index - 1]
            for sample in from..<start {
                let through = Float(sample - from + 1) / Float(start - from + 1)
                out[sample] *= previous + (gain[index] - previous) * through
            }
            for sample in start..<end { out[sample] *= gain[index] }
        }
        return out
    }
}

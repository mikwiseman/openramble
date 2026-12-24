import DictationCore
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

/// The stretches between pauses inside a long imported file, brought to one level.
///
/// Used ONLY for file import (`FileTranscriber`), never for live dictation:
/// in dictation a quieter stretch after or before the user is a background talker
/// in a pause, whereas in an imported multi-speaker recording or podcast, speakers
/// sit 20–40 dB apart across stretches and a quieter stretch loses words if left
/// unlevelled.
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

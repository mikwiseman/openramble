import Foundation

/// A person's voice in a café that is not there.
///
/// Right after the lesson Ramble shows what the lesson was good for: the first
/// lines the person has just read, with a café around them and a stranger who
/// never stops talking, before, between and after the lines. Nothing plays and
/// nobody goes anywhere; the sounds are added up here, and the engine hears the
/// sum twice, with the voice and without it.
///
/// Loudness is chosen so that the difference is plain and the task is fair: the
/// stranger is 3 dB under the person, as somebody at the next table is, and the
/// café 10 dB. The same as `core/ramble-audio/src/cafe.rs`.
public enum VoiceInACafe {
    /// A person is brought to this loudness, and the café is recorded for it.
    static let voice: Float = 0.05
    /// The stranger alone, before the person begins and after they end.
    static let before = 2.0
    static let after = 1.2
    /// Two lines of the lesson end somewhere here, seconds.
    static let shortest = 5.5
    static let longest = 9.0
    /// Too little to show anything.
    static let least = 3.0
    static let rate = 16_000
    static let frame = rate / 40

    static func at(_ seconds: Double) -> Int { Int(seconds * Double(rate)) }

    /// The lesson as it would have sounded in the café: 16 kHz mono, like both
    /// of its parts. `nil` when there is too little of a voice.
    public static func mix(lesson: [Float], cafe: [Float]) -> [Float]? {
        let own = firstLines(of: lesson)
        let loud = loudness(own)
        guard own.count >= at(least), loud > 0, !cafe.isEmpty else { return nil }
        var mix = (0..<(at(before) + own.count + at(after))).map { cafe[$0 % cafe.count] }
        for (index, sample) in own.enumerated() { mix[at(before) + index] += sample * voice / loud }
        let peak = mix.reduce(Float(0)) { max($0, abs($1)) }
        let gain = 0.9 / max(peak, 0.2)
        return mix.map { $0 * gain }
    }

    private static func energies(_ samples: ArraySlice<Float>) -> [Float] {
        stride(from: samples.startIndex, through: samples.endIndex - frame, by: frame).map { start in
            samples[start..<start + frame].reduce(Float(0)) { $0 + $1 * $1 } / Float(frame)
        }
    }

    /// How loud the voice is while it speaks. The room between the words does
    /// not count.
    static func loudness(_ samples: ArraySlice<Float>) -> Float {
        let frames = energies(samples)
        let loudest = frames.max() ?? 0
        let voiced = frames.filter { $0 > 0.01 * loudest }
        guard !voiced.isEmpty else { return 0 }
        return (voiced.reduce(0, +) / Float(voiced.count)).squareRoot()
    }

    /// The first two lines or so: from the first word to the stillest quarter
    /// of a second in which the second line can end.
    private static func firstLines(of whole: [Float]) -> ArraySlice<Float> {
        let all = energies(whole[...])
        let loudest = all.max() ?? 0
        let first = all.firstIndex { $0 > 0.01 * loudest } ?? 0
        let lesson = whole[(max(0, first - 4) * frame)...]
        guard lesson.count > at(longest) else { return lesson }
        let frames = energies(lesson.prefix(at(longest)))
        let still = rate / 4 / frame
        let end = (at(shortest) / frame..<frames.count - still)
            .map { ($0, frames[$0..<$0 + still].reduce(0, +)) }
            .min { $0.1 < $1.1 }
        guard let end else { return lesson }
        return lesson.prefix((end.0 + still / 2) * frame)
    }
}

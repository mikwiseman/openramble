import DictationCore
import Foundation

/// Synthetic levels and word times, with no voiceprint or recorded speech.
func recordVoiceLock(to output: URL) throws {
    struct Example: Encodable {
        let signal: [[Double]]
        let times: [[Double]]
        let keep: [Bool]
        let ranges: [[Int]]
        let indices: [Int]
    }

    func record(_ signal: [[Double]], _ times: [[Double]], _ keep: [Bool]) -> Example {
        let samples = signal.flatMap { [Float](repeating: Float($0[1]), count: Int($0[0])) }
        let ranges = VoiceLockPhrases.ranges(in: samples)
        let words = times.map { ASRResult.Word(text: "", start: $0[0], end: $0[1]) }
        let decisions: [VoiceLockDecision] = keep.map {
            $0 ? .keep(.speakerMatched) : .suppressStranger(score: 0.1)
        }
        let indices = VoiceLockPhrases.keptIndices(words: words, ranges: ranges, decisions: decisions)
        return Example(signal: signal, times: times, keep: keep,
                       ranges: ranges.map { [$0.lowerBound, $0.upperBound] }, indices: indices)
    }

    let sound = [16000.0, 0.1]
    let pause = [5600.0, 0.001]
    let abc = [sound, pause, sound, pause, sound]
    let times = [[0.1, 0.5], [1.1, 1.3], [1.5, 1.7], [2.8, 3.1], [3.2, 3.4]]
    let examples = [
        record(abc, times, [true, false, true]),
        record(abc, times, [false, true, false]),
        record(abc, times, [false, false, false]),
        record(abc, times, [false]),
        record([sound, [5440, 0], sound], [[0, 1], [1.5, 2]], [true]),
        record([pause, sound, pause], [[0, 0], [0.1, 0.2], [2, 3]], [false]),
        record([], [], [])
    ]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let lines = try examples.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
    try (lines.joined(separator: "\n") + "\n").write(to: output, atomically: true, encoding: .utf8)
}

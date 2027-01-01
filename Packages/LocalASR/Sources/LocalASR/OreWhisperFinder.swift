import DictationCore
import Foundation
import ORE

/// Finds what was whispered in a take by its sound alone (`engine/src/ore_tone.c`).
/// It keeps nothing: no sound, no words and nothing about the voice.
public enum OreWhisperFinder {
    /// A second at a time, so that a take nobody waits for any more lets go soon.
    private static let piece = 16_000

    /// `samples`: a whole take, 16 kHz. Nil where the sound doesn't say for sure
    /// how the take was spoken: too short, too noisy, clipped.
    public static func parts(of samples: [Float]) -> WhisperedParts? {
        let bytes = ore_tone_bytes(samples.count)
        guard !samples.isEmpty, bytes > 0, let memory = malloc(bytes) else { return nil }
        defer { free(memory) }
        guard let tone = ore_tone_start(memory, bytes, samples.count) else { return nil }
        let isHeard = samples.withUnsafeBufferPointer { all in
            stride(from: 0, to: all.count, by: piece).allSatisfy { start in
                !Task.isCancelled && ore_tone_push(tone, all.baseAddress! + start, min(piece, all.count - start)) == 0
            }
        }
        var take = ore_tone_result()
        guard isHeard, ore_tone_finish(tone, nil, 0, nil, &take, nil) == 0 else { return nil }
        let parts = (0..<ore_tone_spans(tone)).compactMap { at -> ClosedRange<TimeInterval>? in
            var span = ore_tone_span()
            guard ore_tone_span_at(tone, at, &span) == 0, span.start_ms < span.end_ms else { return nil }
            return TimeInterval(span.start_ms) / 1_000...TimeInterval(span.end_ms) / 1_000
        }
        guard take.voice != Int32(ORE_TONE_UNKNOWN) || !parts.isEmpty else { return nil }
        return WhisperedParts(parts: parts, isWhole: take.voice == Int32(ORE_TONE_WHISPER))
    }
}

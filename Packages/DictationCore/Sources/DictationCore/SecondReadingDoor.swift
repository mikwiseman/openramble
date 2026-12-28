import Foundation

/// One door through which every second-reading text and owner-likeness check
/// passes after Voice Lock refused stretches of a take.
///
/// Two rules:
/// 1. **Text admission (`admit`)**: Ask which stretch `heard` the reader heard.
///    If all of `heard` is allowed (including when nothing was refused), the
///    reply passes untouched. If any refused stretch overlaps `heard`, an
///    untimed or partially timed reply is never used; a completely timed reply
///    keeps only words whose finite midpoint (`start <= end`) lies outside
///    every refused stretch.
/// 2. **Owner likeness (`allowedAudio`, `untimedInput`, `allowedLock`,
///    `allowedWhisperSteps`)**: Likeness to the owner is asked of the allowed
///    sound alone — never of a refused stretch.
public struct SecondReadingDoor: Sendable, Equatable {
    public static let open = SecondReadingDoor(.none)
    /// Samples per 80 ms speaker likeness row at 16 kHz.
    public static let lockRowSamples = 1_280

    public let refused: RefusedSound
    public var isOpen: Bool { refused.isEmpty }

    public init(_ refused: RefusedSound = .none) {
        self.refused = refused
    }

    // MARK: - Sound & likeness selection

    /// Whether every sample in `sound` lies outside all refused stretches.
    /// When stretches were refused, an empty range proves no allowed sound.
    public func allowsAll(of sound: Range<Int>) -> Bool {
        guard !refused.isEmpty else { return true }
        guard !sound.isEmpty else { return false }
        return !refused.stretches.contains { $0.overlaps(sound) }
    }

    /// Non-empty sorted stretches of `sound` outside every refused stretch.
    public func allowedRanges(in sound: Range<Int>) -> [Range<Int>] {
        guard !sound.isEmpty else { return [] }
        guard !refused.isEmpty else { return [sound] }
        var out: [Range<Int>] = []
        var cursor = sound.lowerBound
        for stretch in refused.stretches {
            if stretch.upperBound <= cursor { continue }
            if stretch.lowerBound >= sound.upperBound { break }
            if stretch.lowerBound > cursor { out.append(cursor..<stretch.lowerBound) }
            cursor = max(cursor, stretch.upperBound)
            if cursor >= sound.upperBound { return out }
        }
        if cursor < sound.upperBound { out.append(cursor..<sound.upperBound) }
        return out
    }

    /// Whether `sound` contains at least one sample outside every refused stretch.
    public func hasAllowedSound(in sound: Range<Int>) -> Bool {
        !allowedRanges(in: sound).isEmpty
    }

    /// Samples from `samples` strictly outside every refused stretch.
    /// Returns `samples` without copying when nothing was refused.
    public func allowedAudio(in samples: [Float]) -> [Float] {
        guard !refused.isEmpty else { return samples }
        let ranges = allowedRanges(in: samples.indices)
        guard !ranges.isEmpty else { return [] }
        if ranges.count == 1, ranges[0] == samples.indices { return samples }
        var out: [Float] = []
        out.reserveCapacity(ranges.reduce(0) { $0 + $1.count })
        for range in ranges { out.append(contentsOf: samples[range]) }
        return out
    }

    /// Permitted contiguous prefix of `samples` for an untimed reader, paired
    /// with the take-clock stretch `heard` it covers. `nil` when empty or a
    /// refused stretch overlaps sample 0.
    public func untimedInput(of samples: [Float]) -> (samples: [Float], heard: Range<Int>)? {
        guard let prefix = refused.permittedPrefix(of: samples.indices) else { return nil }
        return (prefix == samples.indices ? samples : Array(samples[prefix]), prefix)
    }

    /// Clips `stretches` to `prefix`, falling back to one stretch when none overlap.
    func clipped(_ stretches: [TakeStretch], to prefix: Range<Int>, fallbackText: String) -> [TakeStretch] {
        let clipped = stretches.compactMap { stretch -> TakeStretch? in
            let start = max(stretch.range.lowerBound, prefix.lowerBound)
            let end = min(stretch.range.upperBound, prefix.upperBound)
            return start < end ? TakeStretch(range: start..<end, text: stretch.text) : nil
        }
        return clipped.isEmpty ? [TakeStretch(range: prefix, text: fallbackText)] : clipped
    }

    /// 80 ms Voice Lock rows `[sim_short, sim_long, rel_energy, voiced]` outside
    /// every refused stretch. Untouched when nothing was refused.
    public func allowedLock(_ lock: [Float], step: Int = SecondReadingDoor.lockRowSamples) -> [Float] {
        guard !refused.isEmpty, step > 0, lock.count >= 4, lock.count.isMultiple(of: 4) else { return lock }
        let rows = lock.count / 4
        var out: [Float] = []
        out.reserveCapacity(lock.count)
        for row in 0..<rows where allowsAll(of: (row * step)..<((row + 1) * step)) {
            out.append(contentsOf: lock[(row * 4)..<(row * 4 + 4)])
        }
        return out
    }

    /// 80 ms `WhisperMode.Step` rows outside every refused stretch.
    /// Untouched when nothing was refused.
    public func allowedWhisperSteps(
        _ steps: [WhisperMode.Step], step: Int = SecondReadingDoor.lockRowSamples
    ) -> [WhisperMode.Step] {
        guard !refused.isEmpty, step > 0 else { return steps }
        return steps.enumerated().compactMap { row, value in
            allowsAll(of: (row * step)..<((row + 1) * step)) ? value : nil
        }
    }

    // MARK: - Text admission

    /// Admits an untimed text only when every sample in `heard` was allowed.
    public func admit(untimed text: String, heard: Range<Int>) -> String? {
        allowsAll(of: heard) ? text : nil
    }

    /// Admits timed words whose finite midpoint (`start <= end`) lies outside
    /// every refused stretch.
    public func admit(words: [ASRResult.Word], heard: Range<Int>) -> [ASRResult.Word] {
        allowsAll(of: heard) ? words : refused.allowedWords(words)
    }

    /// Admits a timed text and its words from `heard`.
    ///
    /// - When all of `heard` is allowed, returns `(text, words)` untouched.
    /// - When a refused stretch overlaps `heard`, every whitespace token of
    ///   `text` must align 1-to-1 with `words`; untimed or partially timed
    ///   replies return `nil`. Surviving allowed words rebuild `text` when any
    ///   word was dropped; non-empty text with zero surviving words returns `nil`.
    public func admit(
        text: String,
        words: [ASRResult.Word],
        heard: Range<Int>
    ) -> (text: String, words: [ASRResult.Word])? {
        guard !allowsAll(of: heard) else { return (text, words) }
        let textTokens = text.split(whereSeparator: \.isWhitespace)
        if textTokens.isEmpty {
            return words.allSatisfy { $0.text.allSatisfy(\.isWhitespace) } ? (text, []) : nil
        }
        let nonEmptyWords = words.filter { !$0.text.allSatisfy(\.isWhitespace) }
        let wordTokens = nonEmptyWords.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
        guard textTokens.count == wordTokens.count,
              zip(textTokens, wordTokens).allSatisfy({ $0 == $1 }) else {
            return nil
        }
        let kept = refused.allowedWords(nonEmptyWords)
        guard !kept.isEmpty else { return nil }
        let admittedText = kept.count == nonEmptyWords.count
            ? text
            : kept.map(\.text).joined(separator: " ")
        return (admittedText, kept)
    }

    /// Admits a timed `ASRResult` from `heard`.
    public func admit(_ result: ASRResult, heard: Range<Int>) -> ASRResult? {
        guard !allowsAll(of: heard) else { return result }
        guard let admitted = admit(text: result.text, words: result.words, heard: heard) else { return nil }
        if admitted.text == result.text, admitted.words == result.words { return result }
        return ASRResult(
            text: admitted.text,
            words: admitted.words,
            audioDuration: result.audioDuration,
            processingDuration: result.processingDuration,
            engineDispatchDuration: result.engineDispatchDuration,
            queueingDuration: result.queueingDuration,
            decodingDuration: result.decodingDuration,
            melDuration: result.melDuration,
            encodeDuration: result.encodeDuration,
            decodeDuration: result.decodeDuration,
            usedSpeakerConditioning: result.usedSpeakerConditioning,
            engineRun: result.engineRun
        )
    }
}

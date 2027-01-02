import Foundation

/// A pause can leave too little speech for the recognizer. Keep the first
/// reading of the preceding piece, even if the longer reading disagrees.
public enum EmptyPiece {
    public typealias Detector = @Sendable (Int, [Float]) async throws -> Bool?
    public typealias Reader = @Sendable ([Float]) async throws -> ASRResult

    /// A file or a phone keeps only the last piece, never a growing prefix.
    public struct Previous: Sendable {
        let samples: [Float]
        let text: String

        public init?(_ samples: [Float], _ result: ASRResult) {
            guard !result.usedSpeakerConditioning, !result.strangerAlone else { return nil }
            self.samples = samples
            text = result.text
        }
    }

    /// File readers already handle a failed piece (partial transcript or
    /// whole-file fallback). Don't publish confirmed missing speech as silence.
    public static func checked(
        _ result: ASRResult, samples: [Float], at offset: Int, after: Bool,
        previous: Previous?, limit: Int = 30 * 16_000,
        hasSpeechAfter: Detector?, transcribe: Reader
    ) async throws -> ASRResult {
        guard let previous, let hasSpeechAfter, !result.usedSpeakerConditioning, !result.strangerAlone,
              result.text.allSatisfy(\.isWhitespace),
              let read = try await retry(
                previous: previous.samples[...], text: previous.text, samples: samples[...],
                offset: offset, after: after, limit: limit, hasSpeechAfter: hasSpeechAfter, transcribe: transcribe
              ) else { return result }
        guard !read.text.isEmpty else {
            throw ASREngineError.inferenceFailed("speech was missing from a piece")
        }
        return ASRResult(
            text: read.text, words: read.words, audioDuration: result.audioDuration,
            processingDuration: result.processingDuration + read.processingDuration,
            engineDispatchDuration: result.engineDispatchDuration + read.engineDispatchDuration,
            usedSpeakerConditioning: read.usedSpeakerConditioning
        )
    }

    /// nil means no retry. An empty result means speech is still missing.
    /// A reading with left overlap already had its short retry.
    static func retry(
        previous: ArraySlice<Float>, text: String, samples: ArraySlice<Float>,
        offset: Int, after: Bool, overlap: Int = 0, limit: Int = 30 * 16_000,
        mayRetry: Bool = true, veto: @Sendable () -> Void = {},
        hasSpeechAfter: Detector, transcribe: Reader
    ) async throws -> ASRResult? {
        let short = min(previous.count, 2 * 16_000)
        let window = Array(previous.suffix(short) + samples)
        let speech = try? await hasSpeechAfter(short, window)
        try Task.checkCancellation()
        // Even an inconclusive answer can hide a retraction after a command.
        if speech != false { veto() }
        guard speech == true, mayRetry else { return nil }

        let longest = min(previous.count, max(0, min(limit, 30 * 16_000) - samples.count))
        var processing = 0.0, dispatch = 0.0
        var kept: [ASRResult.Word] = []
        var added = ""
        var conditioned = false
        var tried = overlap
        for context in [min(short, longest), longest] where context > tried {
            tried = context
            try Task.checkCancellation()
            let audio = context == short ? window : Array(previous.suffix(context) + samples)
            let cut = RecognitionCut.piece(before: offset > context, after: after, from: offset - context)
            let read: ASRResult
            do {
                read = try await RecognitionCut.$current.withValue(cut) { try await transcribe(audio) }
            } catch is CancellationError {
                throw CancellationError()
            } catch ASREngineError.cancelled {
                throw ASREngineError.cancelled
            } catch {
                // The original words still stand if the extra read failed.
                try Task.checkCancellation()
                break
            }
            try Task.checkCancellation()
            processing += read.processingDuration
            dispatch += read.engineDispatchDuration
            conditioned = read.usedSpeakerConditioning
            guard !read.strangerAlone else { return nil }
            if read.words.isEmpty {
                added = suffix(of: read.text, following: text)
            } else {
                let boundary = Double(context) / 16_000
                kept = read.words.filter { $0.start >= boundary }.shifted(by: -context)
                // A word already written can finish a little late. A different
                // word straddling the cut belongs to the recovered phrase.
                if context > short,
                   let at = read.words.lastIndex(where: { $0.start < boundary && $0.end > boundary }),
                   case let crossing = read.words[at],
                   !isWritten(crossing.text, after: at > 0 ? read.words[at - 1].text : "", at: text) {
                    kept.insert(.init(text: crossing.text, start: 0, end: crossing.end - boundary,
                                      confidence: crossing.confidence), at: 0)
                }
                added = kept.map(\.text).joined(separator: " ")
            }
            if EmptyTakeFallback.hasSpokenContent(added) { break }
            if conditioned { return nil }
            added = ""
            kept = []
        }
        return ASRResult(
            text: added, words: kept, audioDuration: Double(samples.count) / 16_000,
            processingDuration: processing, engineDispatchDuration: dispatch,
            usedSpeakerConditioning: conditioned
        )
    }

    /// The word at the cut already ends the text: the same word, perhaps cut
    /// off, or the one before a last word that was only half heard.
    static func isWritten(_ word: String, after before: String, at text: String) -> Bool {
        let end = text.split(whereSeparator: \.isWhitespace).suffix(3).map { LeadingEar.letters(of: String($0)) }
        let word = LeadingEar.letters(of: word)
        guard let last = end.last else { return true }
        if last == word || min(last.count, word.count) >= 3 && (last.starts(with: word) || word.starts(with: last)) {
            return true
        }
        return end.count == 3 && end[1] == word && end[0] == LeadingEar.letters(of: before)
    }

    /// Without a clock, only a shared run of words locates the cut. Match the
    /// longest suffix first so repeated words in the context stay there.
    static func suffix(of reading: String, following previous: String) -> String {
        let left = previous.split(whereSeparator: \.isWhitespace).map { LeadingEar.letters(of: String($0)) }
        let words = reading.split(whereSeparator: \.isWhitespace)
        let right = words.map { LeadingEar.letters(of: String($0)) }
        for count in stride(from: min(left.count, right.count), through: 1, by: -1) {
            if left.suffix(count).elementsEqual(right.prefix(count)), !right[count - 1].isEmpty {
                return words.dropFirst(count).joined(separator: " ")
            }
        }
        return ""
    }
}

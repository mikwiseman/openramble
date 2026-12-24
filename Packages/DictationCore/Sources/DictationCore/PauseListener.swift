import Foundation

/// Hears the thinking pauses of one take a second time (`ThinkingPauses`).
///
/// Most of it happens while the person still speaks, right after the piece
/// with the pause was recognized. What is left when the key comes up gets a
/// short time and no more: a wrong stop is a smaller harm than a wait.
final class PauseListener: @unchecked Sendable {
    /// How long a finished take may wait for the pauses nobody has heard yet.
    /// One stretch takes about a tenth of a second.
    static let patience: Duration = .milliseconds(400)
    /// With less sound than this after a pause the answer is not final.
    private static let enoughAfter = ThinkingPauses.seconds(3)

    /// What the second listen has at one pause, in samples of the whole take.
    private struct Heard {
        let quiet: Range<Int>
        let words: [ASRResult.Word]
        /// How much sound followed the pause at that time.
        let after: Int
    }

    private struct Piece {
        let base: Int
        let samples: [Float]
        let words: [ASRResult.Word]
    }

    private let transcribe: @Sendable ([Float]) async throws -> ASRResult
    private let lock = NSLock()
    private var heard: [Heard] = []
    /// The last recognized piece, for the pause between it and the next.
    private var last: Piece?
    private var processing: TimeInterval = 0
    private var hasBegun = false

    /// Whether the engine heard anything for this take but the take itself.
    /// Then its last run is no longer the take, and it cannot be asked how a
    /// word of it sounded.
    var hasListened: Bool { lock.withLock { hasBegun } }

    init(transcribe: @escaping @Sendable ([Float]) async throws -> ASRResult) {
        self.transcribe = transcribe
    }

    /// Listens to the pauses in a piece of the running take and to the one
    /// before it. `isKept` is false for a piece that may still grow.
    func listen(
        to result: ASRResult, samples: [Float], baseOffset: Int, isKept: Bool,
        goesOn: @Sendable () -> Bool
    ) async {
        let piece = lock.withLock {
            defer { if isKept { last = Piece(base: baseOffset, samples: samples, words: result.words) } }
            return Self.joined(last, with: Piece(base: baseOffset, samples: samples, words: result.words))
        }
        let doubts = ThinkingPauses.doubts(in: piece.words, samples: piece.samples).filter { doubt in
            let after = piece.samples.count - doubt.quiet.upperBound
            // The next piece brings more of what follows.
            if isKept, after < Self.enoughAfter { return false }
            guard let known = known(doubt.quiet.moved(by: piece.base)) else { return true }
            return known.after < Self.enoughAfter && after >= Self.enoughAfter
        }
        for listen in ThinkingPauses.listens(for: doubts, words: piece.words, samples: piece.samples) {
            guard goesOn(), !Task.isCancelled, await hear(listen, in: piece) else { return }
        }
    }

    /// The finished take without the stops that no second listen wrote.
    func settled(_ result: ASRResult, samples: [Float]) async -> ASRResult {
        let written = result.text.split(whereSeparator: \.isWhitespace)
        guard written.count == result.words.count, zip(written, result.words).allSatisfy({ $0 == $1.text }) else {
            return result
        }
        let doubts = ThinkingPauses.doubts(in: result.words, samples: samples)
        guard !doubts.isEmpty else { return result }
        let before = lock.withLock { processing }
        let take = Piece(base: 0, samples: samples, words: result.words)
        let listens = ThinkingPauses.listens(
            for: doubts.filter { known($0.quiet) == nil }, words: result.words, samples: samples
        )
        if !listens.isEmpty {
            try? await withTranscriptionDeadline(Self.patience) { [self] in
                for listen in listens {
                    guard !Task.isCancelled, await hear(listen, in: take) else { return }
                }
            }
        }
        var answers: [Int: ThinkingPauses.Answer] = [:]
        for doubt in doubts {
            guard let known = known(doubt.quiet) else { continue }
            answers[doubt.word] = ThinkingPauses.answer(
                known.words, between: result.words[doubt.word - 1].text, and: result.words[doubt.word].text
            )
        }
        guard !answers.isEmpty else { return result }
        let words = ThinkingPauses.applying(answers, to: result.words)
        return result.rewritten(words, waitedFurther: lock.withLock { processing } - before)
    }

    /// Hears one stretch and keeps what stands at its pauses. False when the
    /// recognizer failed or was stopped: the take itself has its words already.
    private func hear(_ listen: ThinkingPauses.Listen, in piece: Piece) async -> Bool {
        // Before the engine has it: a listen that ran out of time counts too.
        lock.withLock { hasBegun = true }
        guard let result = try? await transcribe(listen.samples) else { return false }
        lock.withLock {
            processing += result.processingDuration
            for middle in listen.middles {
                let quiet = middle.doubt.quiet.moved(by: piece.base)
                heard.removeAll { $0.quiet.overlaps(quiet) }
                heard.append(Heard(
                    quiet: quiet,
                    words: ThinkingPauses.around(middle.time, in: result.words),
                    after: piece.samples.count - middle.doubt.quiet.upperBound
                ))
            }
        }
        return true
    }

    private func known(_ quiet: Range<Int>) -> Heard? {
        lock.withLock { heard.first { $0.quiet.overlaps(quiet) } }
    }

    /// `piece` with the end of the one before it.
    private static func joined(_ last: Piece?, with piece: Piece) -> Piece {
        guard let last, last.base + last.samples.count == piece.base else { return piece }
        let from = max(0, last.samples.count - 2 * ThinkingPauses.around)
        let start = ThinkingPauses.time(from)
        let shift = ThinkingPauses.time(last.samples.count - from)
        return Piece(
            base: last.base + from,
            samples: last.samples[from...] + piece.samples,
            words: last.words.filter { $0.start >= start }.map { $0.moved(by: -start) }
                + piece.words.map { $0.moved(by: shift) }
        )
    }
}

private extension Range<Int> {
    func moved(by samples: Int) -> Self { (lowerBound + samples)..<(upperBound + samples) }
}

private extension ASRResult {
    func rewritten(_ words: [Word], waitedFurther seconds: TimeInterval) -> Self {
        Self(
            text: words.map(\.text).joined(separator: " "),
            words: words,
            audioDuration: audioDuration,
            processingDuration: processingDuration + seconds,
            engineDispatchDuration: engineDispatchDuration,
            queueingDuration: queueingDuration,
            decodingDuration: decodingDuration,
            melDuration: melDuration,
            encodeDuration: encodeDuration,
            decodeDuration: decodeDuration,
            usedSpeakerConditioning: usedSpeakerConditioning
        )
    }
}

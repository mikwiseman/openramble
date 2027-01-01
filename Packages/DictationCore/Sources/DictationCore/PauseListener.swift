import Foundation

/// Hears the thinking pauses of one take a second time (`ThinkingPauses`).
///
/// Most of it happens while the person still speaks, right after the piece
/// with the pause was recognized. What is left when the key comes up gets a
/// short time and no more: a wrong stop is a smaller harm than a wait.
public final class PauseListener: @unchecked Sendable {
    /// How long a finished take may wait for the pauses nobody has heard yet.
    /// One stretch takes about a tenth of a second.
    public static let patience: Duration = .milliseconds(400)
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
        var peak = SpeechSegmenter.Parameters.defaultSpeechPeak
    }

    private let transcribe: @Sendable ([Float]) async throws -> ASRResult
    private let lock = NSLock()
    private var heard: [Heard] = []
    /// The last recognized piece, for the pause between it and the next.
    private var last: Piece?
    private var processing: TimeInterval = 0
    private var hasBegun = false
    private var deadline: ContinuousClock.Instant?
    private var remaining = PauseListener.patience
    private var pending: AsyncStream<ASRResult>.Continuation?

    /// Whether the engine heard anything for this take but the take itself.
    /// Then its last run is no longer the take, and it cannot be asked how a
    /// word of it sounded.
    var hasListened: Bool { lock.withLock { hasBegun } }

    public init(transcribe: @escaping @Sendable ([Float]) async throws -> ASRResult) {
        self.transcribe = transcribe
    }

    /// The listen in progress and any left for settlement share one wait.
    /// Waking the waiter must not depend on native work noticing cancellation.
    func keyUp() {
        let end = ContinuousClock.now + Self.patience
        let current = lock.withLock { () -> AsyncStream<ASRResult>.Continuation? in
            guard deadline == nil else { return nil }
            deadline = end
            return pending
        }
        if let current {
            Task {
                try? await Task.sleep(until: end, clock: .continuous)
                current.finish()
            }
        }
    }

    /// Listens to the pauses in a piece of the running take and to the one
    /// before it. `isKept` is false for a piece that may still grow. Speech
    /// reaches `peak`, which is lower for a quiet voice.
    public func listen(
        to result: ASRResult, samples: [Float], baseOffset: Int, isKept: Bool,
        peak: Float = SpeechSegmenter.Parameters.defaultSpeechPeak, goesOn: @Sendable () -> Bool
    ) async {
        let new = Piece(base: baseOffset, samples: samples, words: result.words, peak: peak)
        let piece = lock.withLock {
            defer { if isKept { last = new } }
            return Self.joined(last, with: new)
        }
        let doubts = ThinkingPauses.doubts(in: piece.words, samples: piece.samples, peak: peak).filter { doubt in
            let after = piece.samples.count - doubt.quiet.upperBound
            // The next piece brings more of what follows.
            if isKept, after < Self.enoughAfter { return false }
            guard let known = known(doubt.quiet.moved(by: piece.base)) else { return true }
            return known.after < Self.enoughAfter && after >= Self.enoughAfter
        }
        for listen in ThinkingPauses.listens(for: doubts, words: piece.words, samples: piece.samples, peak: peak) {
            guard goesOn(), !Task.isCancelled, let result = await hearWhileSpeaking(listen.samples) else { return }
            keep(result, for: listen, in: piece)
        }
    }

    private func hearWhileSpeaking(_ samples: [Float]) async -> ASRResult? {
        let (answers, reply) = AsyncStream<ASRResult>.makeStream()
        guard lock.withLock({
            guard deadline == nil else { return false }
            pending = reply
            hasBegun = true
            return true
        }) else { return nil }
        let work = Task { [transcribe] in
            defer { reply.finish() }
            guard !Task.isCancelled, let result = try? await transcribe(samples) else { return }
            reply.yield(result)
        }
        defer {
            work.cancel()
            lock.withLock {
                pending = nil
                // Charge only the part of this listen that ran after release.
                if let deadline { remaining = ContinuousClock.now.duration(to: deadline) }
            }
        }
        let answer = await answers.first { _ in true }
        if let end = lock.withLock({ deadline }), ContinuousClock.now >= end { return nil }
        return answer
    }

    /// The finished take without the stops that no second listen wrote.
    /// `samples` is the whole take. When `until` is given, caps any post-key-up
    /// pause listening to `until` so total latency stays within a shared budget.
    func settled(_ result: ASRResult, samples: [Float], until bound: ContinuousClock.Instant? = nil) async -> ASRResult {
        let before = lock.withLock { processing }
        await listenToTheRest(of: Piece(base: 0, samples: samples, words: result.words), until: bound)
        return settled(result, waitedFurther: lock.withLock { processing } - before)
    }

    /// Listens to what nobody has heard yet in the end of a take whose pieces
    /// are gone: `tail`, with the kept piece before it, or only that piece.
    public func listenToTheEnd(
        _ tail: ASRResult?, samples: [Float], baseOffset: Int,
        peak: Float = SpeechSegmenter.Parameters.defaultSpeechPeak
    ) async {
        let last = lock.withLock { self.last }
        let end = tail.map {
            Self.joined(last, with: Piece(base: baseOffset, samples: samples, words: $0.words, peak: peak))
        }
        if let piece = end ?? last { await listenToTheRest(of: piece) }
    }

    /// `result` without the stops that no second listen wrote.
    public func settled(_ result: ASRResult) -> ASRResult { settled(result, waitedFurther: 0) }

    private func settled(_ result: ASRResult, waitedFurther seconds: TimeInterval) -> ASRResult {
        let words = result.words
        let written = result.text.split(whereSeparator: \.isWhitespace)
        guard written.count == words.count, zip(written, words).allSatisfy({ $0 == $1.text }) else { return result }
        var answers: [Int: ThinkingPauses.Answer] = [:]
        for known in lock.withLock({ heard }) {
            let middle = ThinkingPauses.time(known.quiet.lowerBound + known.quiet.count / 2)
            guard let next = ThinkingPauses.word(after: middle, in: words) else { continue }
            answers[next] = ThinkingPauses.answer(known.words, between: words[next - 1].text, and: words[next].text)
        }
        guard !answers.isEmpty else { return result }
        return result.rewritten(ThinkingPauses.applying(answers, to: words), waitedFurther: seconds)
    }

    /// Hears the pauses of `piece` that nobody has heard yet, for a short time.
    private func listenToTheRest(of piece: Piece, until bound: ContinuousClock.Instant? = nil) async {
        // The last words or a turn in the queue cost no pause time.
        let baseEnd = ContinuousClock.now + lock.withLock { self.remaining }
        let end = bound.map { min(baseEnd, $0) } ?? baseEnd
        guard ContinuousClock.now < end else { return }
        let doubts = ThinkingPauses.doubts(in: piece.words, samples: piece.samples, peak: piece.peak)
            .filter { known($0.quiet.moved(by: piece.base)) == nil }
        guard !doubts.isEmpty else { return }
        let listens = ThinkingPauses.listens(
            for: doubts, words: piece.words, samples: piece.samples, peak: piece.peak
        )
        let remaining = ContinuousClock.now.duration(to: end)
        guard remaining > .zero else { return }
        try? await withTranscriptionDeadline(remaining) { [self] in
            for listen in listens {
                guard !Task.isCancelled, ContinuousClock.now < end else { return }
                // Even a listen that ran out of time displaced the sound.
                lock.withLock { hasBegun = true }
                guard let result = try? await transcribe(listen.samples),
                      !Task.isCancelled, ContinuousClock.now < end else { return }
                keep(result, for: listen, in: piece)
            }
        }
    }

    private func keep(_ result: ASRResult, for listen: ThinkingPauses.Listen, in piece: Piece) {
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
                + piece.words.map { $0.moved(by: shift) },
            peak: piece.peak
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
            usedSpeakerConditioning: usedSpeakerConditioning,
            strangerAlone: strangerAlone,
            engineRun: engineRun
        )
    }
}

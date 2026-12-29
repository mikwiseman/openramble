import Foundation

/// Recognizes the pieces of a running take, in the order they were cut.
///
/// Segments arrive from the capture's own queue while the person is still
/// speaking. This type does two things with them and nothing else: it keeps
/// them in order, and it keeps at most one decode in flight — which is not a
/// style choice but the runtime's rule, since only one recognition may run
/// across all sessions of a model.
///
/// **A failed segment does not half-recognize a take.** The first error stops
/// the stream and is reported at the end, so the owner can fall back to
/// recognizing the whole recording the way it always did. Half a transcript
/// silently missing its middle is exactly the failure this project refuses to
/// ship; a slower correct answer is the right trade every time.
public final class StreamedSegmentRecognizer: @unchecked Sendable {
    /// What the stream produced.
    public enum Outcome: Sendable {
        /// Every segment recognized, in order.
        case recognized([String])
        /// A segment failed. Nothing here can be trusted; recognize the whole
        /// take instead. The error is carried so the caller can say why.
        case failed(any Error)
    }

    /// A completed speculative decode covering
    /// `samples[baseOffset ..< baseOffset + sampleCount]`.
    public struct SpeculativeResult: Sendable {
        /// Session that produced this speculative tail, when session-scoped.
        public let session: DictationSessionID?
        /// Committed samples preceding this speculative tail.
        public let baseOffset: Int
        /// Number of samples decoded from `baseOffset`.
        public let sampleCount: Int
        /// Precomputed recognizer output for that slice.
        public let result: ASRResult

        public init(
            baseOffset: Int,
            sampleCount: Int,
            result: ASRResult,
            session: DictationSessionID? = nil
        ) {
            self.session = session
            self.baseOffset = baseOffset
            self.sampleCount = sampleCount
            self.result = result
        }
    }

    private final class SpeculativeSlot: @unchecked Sendable {
        let session: DictationSessionID?
        let baseOffset: Int
        let samples: [Float]
        var sampleCount: Int { samples.count }
        let task: Task<ASRResult?, Never>

        init(session: DictationSessionID?, baseOffset: Int, samples: [Float], task: Task<ASRResult?, Never>) {
            self.session = session
            self.baseOffset = baseOffset
            self.samples = samples
            self.task = task
        }
    }

    public let session: DictationSessionID?
    private let transcribe: @Sendable ([Float]) async throws -> ASRResult
    private let onPartialText: (@Sendable (String) -> Void)?
    /// Every stretch recognized while the take runs, pauses included.
    private let onHeard: (@Sendable (_ result: ASRResult, _ samples: [Float], _ baseOffset: Int) -> Void)?
    /// Hears the thinking pauses of this take a second time.
    private let pauses: PauseListener
    private let lock = NSLock()
    /// The end of the chain. Each submission waits for the previous one, which
    /// is what keeps both the order and the one-at-a-time rule without a queue
    /// of its own.
    private var tail: Task<Void, Never>?
    /// The tail may be waiting behind the active read. Escape must reach both,
    /// including a speculative decode that a commit has adopted.
    private var pending: [Int: @Sendable () -> Void] = [:]
    private var released = false
    /// At most one speculative end-of-speech decode in flight or ready.
    private var speculative: SpeculativeSlot?
    /// Resolved speculative result captured when `finish()` completes without
    /// cancellation.
    private var resolvedSpeculative: SpeculativeResult?
    /// One entry per segment handed over, in order, including the ones that
    /// recognized as nothing. Kept aligned with `sampleCounts` so the owner can
    /// drop the last segment and re-recognize it with the tail.
    private var texts: [String] = []
    /// Each segment's word timings, on the segment's own clock. Aligned with
    /// `texts`.
    private var words: [[ASRResult.Word]] = []
    private var conditioned: [Bool] = []
    private var sampleCounts: [Int] = []
    /// Left-overlap sample count prepended to each submitted segment (`0` for
    /// silence-cut segments; up to `OverlappedStreamPolicy.overlap` for valley cuts, or
    /// also the pieces before it that are read once more with it because of a number).
    private var overlaps: [Int] = []
    /// Whether each submitted segment ended at an unbroken valley cut rather than
    /// a true silence pause.
    private var endedUnbrokenFlags: [Bool] = []
    /// What has been said since the last pause, while it is read in pieces.
    private var stretch: (first: Int, samples: [Float])?
    /// The last reading of such a piece, and its sound.
    private var last: (reading: OverlappedStreamPolicy.Reading, samples: [Float])?
    /// Engine seconds spent on the segments recognized so far.
    private var processing: TimeInterval = 0
    private var failure: (any Error)?
    private var stopped = false
    private var cancelled = false

    public init(
        session: DictationSessionID? = nil,
        transcribe: @escaping @Sendable ([Float]) async throws -> ASRResult,
        onPartialText: (@Sendable (String) -> Void)? = nil,
        onHeard: (@Sendable (_ result: ASRResult, _ samples: [Float], _ baseOffset: Int) -> Void)? = nil
    ) {
        self.session = session
        self.transcribe = transcribe
        self.onPartialText = onPartialText
        self.onHeard = onHeard
        pauses = PauseListener(transcribe: transcribe)
    }

    /// Dispatch a live segmenter event tagged with its emitting session.
    /// Events from any other session are refused.
    public func submit(_ event: LiveSegmentEvent, session eventSession: DictationSessionID?) {
        if let expected = session, eventSession != expected { return }
        submit(event)
    }

    /// Dispatch a live segmenter event (permanent commit, speculative start,
    /// or speculative cancel). Safe to call from the capture queue.
    public func submit(_ event: LiveSegmentEvent) {
        switch event {
        case let .commit(samples):
            submit(samples)
        case let .commitOverlapped(samples, baseOffset, coreCount, overlap, endedUnbroken):
            submitOverlapped(
                samples,
                baseOffset: baseOffset,
                coreCount: coreCount,
                overlap: overlap,
                endedUnbroken: endedUnbroken
            )
        case let .startSpeculative(samples, baseOffset):
            submitSpeculative(samples, baseOffset: baseOffset)
        case .cancelSpeculative:
            cancelSpeculative()
        case .look, .unbroken, .joined:
            break  // for whoever shows the words or reads them again, never for the take
        }
    }

    /// Hand over one finished segment. Returns immediately.
    ///
    /// Safe to call from the capture's queue: nothing here blocks, and the work
    /// happens on the chained task rather than the caller's thread.
    public func submit(_ samples: [Float]) {
        let cancelSlot: SpeculativeSlot? = lock.withLock {
            if stopped || failure != nil || samples.isEmpty {
                return nil
            }
            let previous = tail
            let totalCommitted = sampleCounts.reduce(0, +)
            let prevSpec = speculative
            speculative = nil
            resolvedSpeculative = nil
            let reuseSpec = prevSpec.map {
                $0.baseOffset == totalCommitted && $0.samples == samples
            } ?? false
            let transcribe = self.transcribe
            sampleCounts.append(samples.count)
            stretch = nil
            overlaps.append(0)
            endedUnbrokenFlags.append(false)
            let task = Task { [weak self] in
                defer { self?.finishedPiece(at: totalCommitted) }
                await previous?.value
                let specResult = await prevSpec?.task.value
                guard let self else { return }
                // A failure earlier in the chain makes every later segment
                // pointless: the take is going to be recognized whole regardless.
                guard !self.isAbandoned else { return }
                if reuseSpec, let result = specResult {
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.append(
                        text,
                        words: result.words,
                        processing: result.processingDuration,
                        usedSpeakerConditioning: result.usedSpeakerConditioning
                    )
                    await self.listenToPauses(result, samples: samples, baseOffset: totalCommitted, isKept: true)
                    return
                }
                do {
                    let cut = RecognitionCut.piece(before: totalCommitted > 0, after: true, from: totalCommitted)
                    let result = try await RecognitionCut.$current.withValue(cut) {
                        try await transcribe(samples)
                    }
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.append(
                        text,
                        words: result.words,
                        processing: result.processingDuration,
                        usedSpeakerConditioning: result.usedSpeakerConditioning
                    )
                    self.onHeard?(result, samples, totalCommitted)
                    await self.listenToPauses(result, samples: samples, baseOffset: totalCommitted, isKept: true)
                } catch {
                    self.recordFailure(error)
                }
            }
            pending[totalCommitted] = {
                task.cancel()
                prevSpec?.task.cancel()
            }
            tail = task
            return reuseSpec ? nil : prevSpec
        }
        cancelSlot?.task.cancel()
    }

    /// Hand over one finished overlapped piece cut from unbroken noisy speech
    /// (or a silence-ended piece following an unbroken cut). Returns immediately.
    public func submitOverlapped(
        _ samples: [Float],
        baseOffset: Int,
        coreCount: Int,
        overlap: Int,
        endedUnbroken: Bool
    ) {
        let cancelSlot: SpeculativeSlot? = lock.withLock {
            if stopped || failure != nil || samples.isEmpty || coreCount <= 0 || overlap < 0
                || samples.count != overlap + coreCount {
                return nil
            }
            let totalCommitted = sampleCounts.reduce(0, +)
            guard totalCommitted == baseOffset else { return nil }
            let previous = tail
            let prevSpec = speculative
            speculative = nil
            resolvedSpeculative = nil
            let transcribe = self.transcribe
            sampleCounts.append(coreCount)
            overlaps.append(overlap)
            endedUnbrokenFlags.append(endedUnbroken)
            let index = sampleCounts.count - 1
            if overlap == 0 {
                stretch = (index, samples)
            } else if let begun = stretch, begun.samples.count + coreCount <= OverlappedStreamPolicy.longestStretch {
                stretch?.samples += samples.suffix(coreCount)
            } else {
                stretch = nil
            }
            let ended = endedUnbroken ? nil : stretch
            if !endedUnbroken { stretch = nil }
            let task = Task { [weak self] in
                defer { self?.finishedPiece(at: totalCommitted) }
                await previous?.value
                _ = await prevSpec?.task.value
                guard let self else { return }
                guard !self.isAbandoned else { return }
                do {
                    @Sendable func read(_ samples: [Float]) async throws -> ASRResult {
                        let start = baseOffset + coreCount - samples.count
                        let cut = RecognitionCut.piece(before: start > 0, after: true, from: start)
                        return try await RecognitionCut.$current.withValue(cut) { try await transcribe(samples) }
                    }
                    let own = samples, before = overlap > 0 ? self.lock.withLock { self.last } : nil
                    func reading(_ words: [ASRResult.Word]) -> OverlappedStreamPolicy.Reading {
                        .init(words: words, sound: baseOffset - overlap..<baseOffset + coreCount, overlap: overlap)
                    }
                    var samples = samples
                    var result = before?.reading.tearsBehind == true ? nil : try await read(samples)
                    // A number lies at the cut: both sides of it once more in one go. Nobody
                    // waits for that, they are still speaking.
                    if let before, result.map({ reading($0.words).tearsBefore }) ?? true,
                       before.samples.count + coreCount <= OverlappedStreamPolicy.longestAgain {
                        let both = before.samples + own.suffix(coreCount), again = try await read(both)
                        if OverlappedStreamPolicy.mayStand(again.words, for: [before.reading.words, result?.words ?? []]) {
                            (samples, result) = (both, again)
                        }
                    }
                    if result == nil { result = try await read(own) }
                    // At a pause what is still torn is read from the pause before it on.
                    if let ended, overlap > 0, let words = result?.words, self.isTorn(
                        from: ended.first, words: words, overlap: samples.count - coreCount
                    ) {
                        samples = ended.samples
                        result = try await read(samples)
                    }
                    guard let result else { return }
                    let overlap = samples.count - coreCount
                    self.lock.withLock {
                        self.overlaps[index] = overlap
                        self.last = endedUnbroken ? (.init(
                            words: result.words, sound: baseOffset - overlap..<baseOffset + coreCount,
                            overlap: samples.count > own.count ? before?.reading.overlap ?? 0 : overlap
                        ), samples) : nil
                    }
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.append(
                        text,
                        words: result.words,
                        processing: result.processingDuration,
                        usedSpeakerConditioning: result.usedSpeakerConditioning
                    )
                    if overlap == 0 {
                        self.onHeard?(result, samples, baseOffset)
                        if !endedUnbroken {
                            await self.listenToPauses(result, samples: samples, baseOffset: baseOffset, isKept: true)
                        }
                    } else {
                        let coreResult = OverlappedTranscriptJoiner.coreResult(
                            result,
                            overlap: overlap,
                            coreCount: coreCount
                        )
                        let coreSamples = Array(samples.dropFirst(overlap))
                        self.onHeard?(coreResult, coreSamples, baseOffset)
                    }
                } catch {
                    self.recordFailure(error)
                }
            }
            pending[totalCommitted] = { task.cancel() }
            tail = task
            return prevSpec
        }
        cancelSlot?.task.cancel()
    }

    /// Whether a number could be torn between two of the pieces from `first` on, the last
    /// of which has just been read as these words.
    private func isTorn(from first: Int, words last: [ASRResult.Word], overlap: Int) -> Bool {
        lock.withLock {
            OverlappedStreamPolicy.isTorn(OverlappedStreamPolicy.standing(
                words + [last], overlaps: overlaps.prefix(words.count) + [overlap], counts: sampleCounts, from: first
            ))
        }
    }

    private func finishedPiece(at offset: Int) {
        lock.withLock { pending[offset] = nil }
    }

    /// Start a speculative decode of the pending audio while the key is still
    /// held. Cancels any prior speculative decode; errors or cancellations
    /// never poison the committed stream.
    public func submitSpeculative(_ samples: [Float], baseOffset: Int) {
        let previousSlot: SpeculativeSlot? = lock.withLock {
            if stopped || released || cancelled || failure != nil || samples.isEmpty {
                return nil
            }
            let prevSpec = speculative
            let previousCommitted = tail
            let transcribe = self.transcribe
            resolvedSpeculative = nil
            let task = Task<ASRResult?, Never> { [weak self] in
                _ = await prevSpec?.task.value
                await previousCommitted?.value
                guard let self, !Task.isCancelled, !self.isAbandoned else { return nil }
                do {
                    let cut = RecognitionCut.piece(before: baseOffset > 0, after: true, from: baseOffset)
                    let result = try await RecognitionCut.$current.withValue(cut) {
                        try await transcribe(samples)
                    }
                    guard !Task.isCancelled, !self.isAbandoned else { return nil }
                    self.onHeard?(result, samples, baseOffset)
                    await self.listenToPauses(result, samples: samples, baseOffset: baseOffset, isKept: false)
                    return result
                } catch {
                    // Speculative aborts/failures fall back cleanly to key-up decode
                    // without poisoning committed segments.
                    return nil
                }
            }
            speculative = SpeculativeSlot(
                session: session,
                baseOffset: baseOffset,
                samples: samples,
                task: task
            )
            return prevSpec
        }
        previousSlot?.task.cancel()
    }

    /// Immediately abort any in-flight speculative decode and discard its
    /// result (for example, when the person resumes speaking before key-up).
    public func cancelSpeculative() {
        let slot: SpeculativeSlot? = lock.withLock {
            defer {
                speculative = nil
                resolvedSpeculative = nil
            }
            return speculative
        }
        slot?.task.cancel()
    }

    /// If the active speculative decode cannot be reused for `samples` (e.g.,
    /// speech arrived after its cut right before freeze, or the take ends as the
    /// sound of other microphones), cancel it immediately before `finish()` awaits
    /// it so the engine aborts within 10–15 ms.
    public func cancelSpeculativeIfInvalid(
        for samples: [Float],
        consumedSamples: Int,
        minimumSubmissionSamples: Int,
        speechPeak: Float = SpeechSegmenter.Parameters.defaultSpeechPeak
    ) {
        let stale: SpeculativeSlot? = lock.withLock {
            guard let slot = speculative else { return nil }
            let reusable = SpeechSegmenter.canReuseSpeculative(
                samples: samples,
                consumedSamples: consumedSamples,
                speculativeBaseOffset: slot.baseOffset,
                speculativeSampleCount: slot.sampleCount,
                minimumSubmissionSamples: minimumSubmissionSamples,
                speechPeak: speechPeak
            ) && SpeechSegmenter.isSameSound(slot.samples, in: samples, from: slot.baseOffset)
            guard !reusable else { return nil }
            speculative = nil
            resolvedSpeculative = nil
            return slot
        }
        stale?.task.cancel()
    }

    /// Hears the long pauses again while the take still runs. Once the key is
    /// up nothing new begins here: `settled` does the rest, for a short time.
    private func listenToPauses(_ result: ASRResult, samples: [Float], baseOffset: Int, isKept: Bool) async {
        await pauses.listen(to: result, samples: samples, baseOffset: baseOffset, isKept: isKept) { [weak self] in
            self?.lock.withLock { self?.stopped == false && self?.failure == nil } ?? false
        }
    }

    /// The finished take, without the full stops that thinking pauses put into
    /// its sentences. `samples` is the whole take.
    func settled(
        _ result: ASRResult,
        samples: [Float],
        until bound: ContinuousClock.Instant? = nil
    ) async -> ASRResult {
        await pauses.settled(result, samples: samples, until: bound)
    }

    /// Whether a pause was heard a second time, see `PauseListener`.
    var hasListenedToPauses: Bool { pauses.hasListened }

    private var isAbandoned: Bool { lock.withLock { failure != nil || cancelled } }

    private func append(
        _ text: String,
        words segmentWords: [ASRResult.Word],
        processing seconds: TimeInterval,
        usedSpeakerConditioning: Bool
    ) {
        let joined: String? = lock.withLock {
            guard failure == nil, !cancelled else { return nil }
            processing += seconds
            // Appended even when empty. A segment of pure breath recognizes as
            // nothing, and dropping it here would misalign the transcripts from
            // the sample counts — which is what the owner uses to take the last
            // segment back when the tail turns out too short to stand alone.
            // The blanks are filtered where the pieces are joined.
            texts.append(text)
            words.append(segmentWords)
            conditioned.append(usedSpeakerConditioning)
            guard !text.isEmpty else { return nil }
            let count = texts.count
            let hasOverlap = overlaps.prefix(count).contains { $0 > 0 }
            let combined: String
            if hasOverlap {
                var pieces: [OverlappedTranscriptJoiner.Piece] = []
                pieces.reserveCapacity(count)
                var offset = 0
                for idx in 0..<count {
                    let core = idx < sampleCounts.count ? sampleCounts[idx] : 0
                    let ov = idx < overlaps.count ? overlaps[idx] : 0
                    let unbroken = idx < endedUnbrokenFlags.count ? endedUnbrokenFlags[idx] : false
                    pieces.append(OverlappedTranscriptJoiner.Piece(
                        coreStart: offset,
                        coreCount: core,
                        overlap: ov,
                        text: texts[idx],
                        words: words[idx],
                        endedUnbroken: unbroken
                    ))
                    offset += core
                }
                combined = OverlappedTranscriptJoiner.join(pieces, totalSamples: offset).text
            } else {
                combined = texts.filter { !$0.isEmpty }.joined(separator: " ")
            }
            return combined.isEmpty ? nil : combined
        }
        if let joined {
            onPartialText?(joined)
        }
    }

    private func recordFailure(_ error: any Error) {
        lock.withLock { if failure == nil, !cancelled { failure = error } }
    }

    /// Unlike finish(), abandon queued work. Native inference already in
    /// flight may finish, but cannot publish or start the next old fragment.
    public func cancel() {
        let (pieces, spec) = lock.withLock {
            stopped = true
            cancelled = true
            texts.removeAll()
            words.removeAll()
            conditioned.removeAll()
            let currentSpec = speculative
            speculative = nil
            resolvedSpeculative = nil
            defer { pending = [:] }
            return (pending, currentSpec)
        }
        spec?.task.cancel()
        for cancel in pieces.values { cancel() }
    }

    /// Stop waiting for pauses on the same clock even if capture has yet to close.
    func keyUp() {
        lock.withLock { released = true }
        pauses.keyUp()
    }

    /// Wait for everything submitted so far, and say how it went.
    ///
    /// After this returns, no further submission is accepted — the take is
    /// over, and a segment arriving late would append text after the tail the
    /// caller is about to add.
    public func finish() async -> Outcome {
        keyUp()
        // Scoped rather than lock/unlock around the await: `NSLock.lock()` is
        // unavailable from an async context, and holding a lock across a
        // suspension is what it is protecting against.
        let (pending, spec): (Task<Void, Never>?, SpeculativeSlot?) = lock.withLock {
            stopped = true
            return (tail, speculative)
        }

        await pending?.value
        let specResult = await spec?.task.value

        return lock.withLock {
            if cancelled { return .failed(CancellationError()) }
            if let failure { return .failed(failure) }
            if let spec, let result = specResult, speculative === spec {
                resolvedSpeculative = SpeculativeResult(
                    baseOffset: spec.baseOffset,
                    sampleCount: spec.sampleCount,
                    result: result,
                    session: spec.session
                )
            }
            return .recognized(texts)
        }
    }

    /// The precomputed speculative result if one completed cleanly and was not
    /// invalidated before `finish()`.
    public var finishedSpeculativeResult: SpeculativeResult? {
        lock.withLock { resolvedSpeculative }
    }

    /// How many segments have finished. For the speed report, and for tests
    /// that need to know the stream actually ran.
    public var recognizedCount: Int { lock.withLock { texts.count } }

    /// Engine time the recognized segments took, together.
    ///
    /// The tail's own result describes only the tail. A segment still running
    /// when the key comes up is waited for, so without this number a slow one
    /// shows up as a long take beside a fast engine.
    public var recognizedProcessingDuration: TimeInterval { lock.withLock { processing } }

    /// Word timings of the recognized segments, each on its segment's own
    /// clock, aligned with the texts `finish()` returns.
    public var recognizedWords: [[ASRResult.Word]] { lock.withLock { words } }

    /// Whether each recognized segment used native in-encoder speaker
    /// conditioning, aligned with the texts `finish()` returns.
    public var recognizedConditioned: [Bool] { lock.withLock { conditioned } }

    /// Sample counts of the segments handed over, in order.
    ///
    /// The owner needs the last one: if the person releases the key just after
    /// a cut, the tail can be too short for the decoder to be trusted with, and
    /// the cure is to hand back the last segment and recognize it together with
    /// the tail rather than decode a fragment on its own.
    public var submittedSampleCounts: [Int] { lock.withLock { sampleCounts } }

    /// Left-overlap sample counts of the segments handed over, in order.
    public var submittedOverlaps: [Int] { lock.withLock { overlaps } }

    /// Whether each handed-over segment ended at an unbroken valley cut.
    public var submittedEndedUnbroken: [Bool] { lock.withLock { endedUnbrokenFlags } }

    /// Whether the most recently submitted segment ended at an unbroken valley cut.
    public var lastSegmentEndedUnbroken: Bool { lock.withLock { endedUnbrokenFlags.last ?? false } }
}

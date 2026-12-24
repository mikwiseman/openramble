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
        /// Committed samples preceding this speculative tail.
        public let baseOffset: Int
        /// Number of samples decoded from `baseOffset`.
        public let sampleCount: Int
        /// Precomputed recognizer output for that slice.
        public let result: ASRResult

        public init(baseOffset: Int, sampleCount: Int, result: ASRResult) {
            self.baseOffset = baseOffset
            self.sampleCount = sampleCount
            self.result = result
        }
    }

    private final class SpeculativeSlot: @unchecked Sendable {
        let baseOffset: Int
        let sampleCount: Int
        let task: Task<ASRResult?, Never>

        init(baseOffset: Int, sampleCount: Int, task: Task<ASRResult?, Never>) {
            self.baseOffset = baseOffset
            self.sampleCount = sampleCount
            self.task = task
        }
    }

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
    private var fddts: [[VoiceConditioningStep?]] = []
    private var sampleCounts: [Int] = []
    /// Engine seconds spent on the segments recognized so far.
    private var processing: TimeInterval = 0
    private var failure: (any Error)?
    private var stopped = false
    private var cancelled = false

    public init(
        transcribe: @escaping @Sendable ([Float]) async throws -> ASRResult,
        onPartialText: (@Sendable (String) -> Void)? = nil,
        onHeard: (@Sendable (_ result: ASRResult, _ samples: [Float], _ baseOffset: Int) -> Void)? = nil
    ) {
        self.transcribe = transcribe
        self.onPartialText = onPartialText
        self.onHeard = onHeard
        pauses = PauseListener(transcribe: transcribe)
    }

    /// Dispatch a live segmenter event (permanent commit, speculative start,
    /// or speculative cancel). Safe to call from the capture queue.
    public func submit(_ event: LiveSegmentEvent) {
        switch event {
        case let .commit(samples):
            submit(samples)
        case let .startSpeculative(samples, baseOffset):
            submitSpeculative(samples, baseOffset: baseOffset)
        case .cancelSpeculative:
            cancelSpeculative()
        case .look:
            break  // for whoever shows the words, never for the take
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
                $0.baseOffset == totalCommitted && $0.sampleCount == samples.count
            } ?? false
            let transcribe = self.transcribe
            sampleCounts.append(samples.count)
            let task = Task { [weak self] in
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
                        usedSpeakerConditioning: result.usedSpeakerConditioning,
                        speakerConditioningFDDT: result.speakerConditioningFDDT
                    )
                    await self.listenToPauses(result, samples: samples, baseOffset: totalCommitted, isKept: true)
                    return
                }
                do {
                    let cut = RecognitionCut.piece(before: totalCommitted > 0, after: true)
                    let result = try await RecognitionCut.$current.withValue(cut) {
                        try await transcribe(samples)
                    }
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.append(
                        text,
                        words: result.words,
                        processing: result.processingDuration,
                        usedSpeakerConditioning: result.usedSpeakerConditioning,
                        speakerConditioningFDDT: result.speakerConditioningFDDT
                    )
                    self.onHeard?(result, samples, totalCommitted)
                    await self.listenToPauses(result, samples: samples, baseOffset: totalCommitted, isKept: true)
                } catch {
                    self.recordFailure(error)
                }
            }
            tail = task
            return reuseSpec ? nil : prevSpec
        }
        cancelSlot?.task.cancel()
    }

    /// Start a speculative decode of the pending audio while the key is still
    /// held. Cancels any prior speculative decode; errors or cancellations
    /// never poison the committed stream.
    public func submitSpeculative(_ samples: [Float], baseOffset: Int) {
        let previousSlot: SpeculativeSlot? = lock.withLock {
            if stopped || cancelled || failure != nil || samples.isEmpty {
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
                    let cut = RecognitionCut.piece(before: baseOffset > 0, after: true)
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
                baseOffset: baseOffset,
                sampleCount: samples.count,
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
    /// speech arrived after its cut right before freeze), cancel it immediately
    /// before `finish()` awaits it so the engine aborts within 10–15 ms.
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
            )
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
    func settled(_ result: ASRResult, samples: [Float]) async -> ASRResult {
        await pauses.settled(result, samples: samples)
    }

    /// Whether a pause was heard a second time, see `PauseListener`.
    var hasListenedToPauses: Bool { pauses.hasListened }

    private var isAbandoned: Bool { lock.withLock { failure != nil || cancelled } }

    private func append(
        _ text: String,
        words segmentWords: [ASRResult.Word],
        processing seconds: TimeInterval,
        usedSpeakerConditioning: Bool,
        speakerConditioningFDDT: [VoiceConditioningStep?]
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
            fddts.append(speakerConditioningFDDT)
            guard !text.isEmpty else { return nil }
            let combined = texts.filter { !$0.isEmpty }.joined(separator: " ")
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
        let (pending, spec): (Task<Void, Never>?, SpeculativeSlot?) = lock.withLock {
            stopped = true
            cancelled = true
            texts.removeAll()
            words.removeAll()
            conditioned.removeAll()
            fddts.removeAll()
            let currentSpec = speculative
            speculative = nil
            resolvedSpeculative = nil
            return (tail, currentSpec)
        }
        spec?.task.cancel()
        pending?.cancel()
    }

    /// Stop waiting for pauses on the same clock even if capture has yet to close.
    func keyUp() { pauses.keyUp() }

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
                    result: result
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

    /// 80 ms FDDT steps for each recognized segment, aligned with `texts` and `words`.
    public var recognizedFDDT: [[VoiceConditioningStep?]] { lock.withLock { fddts } }

    /// Sample counts of the segments handed over, in order.
    ///
    /// The owner needs the last one: if the person releases the key just after
    /// a cut, the tail can be too short for the decoder to be trusted with, and
    /// the cure is to hand back the last segment and recognize it together with
    /// the tail rather than decode a fragment on its own.
    public var submittedSampleCounts: [Int] { lock.withLock { sampleCounts } }
}

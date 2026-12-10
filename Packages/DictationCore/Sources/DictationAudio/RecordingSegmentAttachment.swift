import DictationCore
import Foundation

/// Hands finished pieces of a running recording to the engine, so the person is
/// not waiting at the end for work that could have happened while they spoke.
///
/// Shaped after `RecordingDiskAttachment` deliberately: it is fed from the same
/// place, inside the sequenced lossless commit, and it must be equally cheap
/// there. `submit` computes one peak and hands an already-owned array to a
/// serial queue — no copy, no file, no lock held across work. Everything that
/// costs anything happens on that queue, off the audio thread.
///
/// The cut rule itself lives in `SpeechSegmenter`, which is pure and tested
/// without a microphone. This type is only the plumbing around it.
final class RecordingSegmentAttachment: @unchecked Sendable {
    /// Its own serial queue, which is also what keeps frames in order.
    ///
    /// `utility` rather than `userInteractive`: nothing here is on the path the
    /// person is waiting on. The whole point is that this work happens early,
    /// so it can afford to yield to the recording and to a dictation that is
    /// actually finishing.
    private let queue = DispatchQueue(
        label: "is.waiwai.dictation.recording-segments",
        qos: .utility
    )

    private let lock = NSLock()
    private var sink: (@Sendable ([Float]) -> Void)?
    private var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
    private var segmenter: SpeechSegmenter
    /// Audio not yet shipped in a segment.
    private var pending: [Float] = []
    /// How much of the recording has left in completed segments.
    ///
    /// The controller needs exactly this number at freeze: everything past it is
    /// the tail nobody has recognized yet.
    private var consumed = 0
    private var closed = false
    /// The end of `pending` the segmenter has not been shown yet, and its
    /// peak. Frames reach it in blocks (`CaptureBlock`), because its pauses
    /// were measured on ~100 ms frames. What is left unshown at freeze is
    /// simply part of the tail.
    private var unshownCount = 0
    private var unshownPeak: Float = 0

    init(segmenter: SpeechSegmenter = SpeechSegmenter()) {
        self.segmenter = segmenter
    }

    /// Where completed segments go. Absent means "do not segment at all", which
    /// is the behaviour every existing caller gets for free.
    func setSink(_ sink: (@Sendable ([Float]) -> Void)?) {
        lock.withLock { self.sink = sink }
    }

    /// Where both committed segments and speculative end-of-speech events go.
    func setLiveSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) {
        lock.withLock { self.liveSink = sink }
    }

    private var hasSink: Bool { lock.withLock { sink != nil || liveSink != nil } }

    /// Called inside the sequenced lossless commit, on the audio thread.
    ///
    /// Returns immediately. The array is retained, not copied: it is already
    /// owned by the caller's turn and nothing mutates it afterwards.
    func submit(_ samples: [Float]) {
        guard hasSink, !samples.isEmpty else { return }
        queue.async { [self] in ingest(samples) }
    }

    private func ingest(_ samples: [Float]) {
        guard !closed else { return }
        var peak = unshownPeak
        for value in samples { peak = max(peak, abs(value)) }

        pending.append(contentsOf: samples)
        unshownCount += samples.count
        unshownPeak = peak
        guard unshownCount >= CaptureBlock.minimumSamples else { return }
        let count = unshownCount
        unshownCount = 0
        unshownPeak = 0
        switch segmenter.observeEvent(peak: peak, count: count) {
        case .none:
            return
        case let .startSpeculative(endOffset):
            guard endOffset > 0, endOffset <= pending.count else { return }
            let liveSink = lock.withLock { self.liveSink }
            guard let liveSink else { return }
            let snapshot = Array(pending[0..<endOffset])
            liveSink(.startSpeculative(samples: snapshot, baseOffset: consumed))
        case .cancelSpeculative:
            let liveSink = lock.withLock { self.liveSink }
            liveSink?(.cancelSpeculative)
        case let .commit(cut):
            // A cut can only be offered for audio already in `pending`, because the
            // segmenter counts exactly the frames handed to it.
            guard cut > 0, cut <= pending.count else { return }

            let segment = Array(pending[0..<cut])
            pending.removeFirst(cut)
            consumed += cut

            let (sink, liveSink) = lock.withLock { (self.sink, self.liveSink) }
            sink?(segment)
            liveSink?(.commit(segment))
        }
    }

    /// Everything submitted so far has been processed; how much left in
    /// segments.
    ///
    /// `sync` is the barrier: by the time it returns, every `submit` that
    /// happened before it has run. Freeze calls this so the tail it hands to the
    /// engine begins exactly where the last segment ended, with no frame counted
    /// twice and none dropped between them.
    func drainConsumedSampleCount() -> Int {
        queue.sync {
            if !closed,
               unshownCount > 0,
               unshownPeak >= segmenter.parameters.speechPeak,
               segmenter.isSpeculativeActive {
                let liveSink = lock.withLock { self.liveSink }
                liveSink?(.cancelSpeculative)
            }
            closed = true
            return consumed
        }
    }
}

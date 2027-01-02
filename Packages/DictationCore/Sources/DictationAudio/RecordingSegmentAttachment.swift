import DictationCore
import Foundation

/// Joins several microphones while the take grows. Called on one queue, in order.
protocol PieceJoining: AnyObject, Sendable {
    /// What one microphone `heard` from `start` on, as it is to be read.
    ///
    /// - Parameter stays: false for a pause that may not be the end of anything.
    func piece(_ heard: [Float], from start: Int, stays: Bool) -> [Float]
}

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
///
/// A take of several microphones is heard with the first one, and its pieces are
/// read from all of them where `PieceJoining` joins them on the way.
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
    /// Session that owns this attachment when bound at admission.
    let session: DictationSessionID?
    private let boundAtInit: Bool
    private var detached = false
    private var sink: (@Sendable ([Float]) -> Void)?
    private var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
    /// A better sound of the take's first samples, see `setEarlySound`.
    private var earlySound: (@Sendable (_ heard: [Float]) -> [Float]?)?
    /// A better sound of every piece, see `setPieces`.
    private var joining: (any PieceJoining)?
    /// Where a piece is joined on the way because nobody pauses.
    private var stretches: QuietestPlace?
    /// Up to here whoever reads ahead has the joined sound.
    private var joined = 0
    private var segmenter: SpeechSegmenter
    /// Audio for the next pause and live looks. Once the front has left this
    /// window, the whole uncommitted range belongs to the frozen PCM or WAV.
    private var pendingStart = 0
    private var pending: [Float] = []
    var retainedSampleCount: Int { queue.sync { pending.count } }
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
    /// When to offer the last seconds to be read, and what counts as speech
    /// there: a whisper too. The pieces keep the fixed limit of `segmenter`,
    /// so a take is cut in the same places whether anybody reads it or not.
    private var looks: LiveLooks
    private var offersLooks: Bool
    private var voice: QuietVoice
    /// How much of the take a look hears. What is shown already stays as it
    /// is, so only the end matters, and a look costs the same in a long take.
    static let lookReach = 10 * 16_000

    /// Ends stretches of unbroken speech for the second recognizer.
    private var quietest: QuietestPlace?
    /// The sound since the last of them, where the first one has taken it already.
    private var unended: (start: Int, samples: [Float]) = (0, [])
    /// Ends shorter ones for the first recognizer, with some of the sound before
    /// each, when `streamsUnbrokenSpeech` is on. Each reads best in pieces of its
    /// own length: the second one writes the text and needs few seams.
    private var places: QuietestPlace?
    private let endsUnbrokenSpeech: Bool
    private let streamsUnbrokenSpeech: Bool
    private let streamsFrom: Int
    /// Trailing samples retained across an unbroken valley cut so the next
    /// piece overlaps by `OverlappedStreamPolicy.overlap` (2.0 s).
    private var overlapTail: [Float] = []

    init(
        segmenter: SpeechSegmenter = SpeechSegmenter(),
        looks: LiveLooks.Parameters? = nil,
        endsUnbrokenSpeech: Bool = false,
        streamsUnbrokenSpeech: Bool = false,
        streamsFrom: Int = OverlappedStreamPolicy.begins,
        session: DictationSessionID? = nil,
        liveSink: (@Sendable (LiveSegmentEvent) -> Void)? = nil,
        boundAtInit: Bool = false
    ) {
        self.session = session
        self.boundAtInit = boundAtInit
        self.liveSink = liveSink
        self.segmenter = segmenter
        self.endsUnbrokenSpeech = endsUnbrokenSpeech
        self.streamsUnbrokenSpeech = streamsUnbrokenSpeech
        self.streamsFrom = streamsFrom
        quietest = endsUnbrokenSpeech ? QuietestPlace() : nil
        places = streamsUnbrokenSpeech ? OverlappedStreamPolicy.places : nil
        self.looks = LiveLooks(parameters: looks ?? .betweenPauses)
        self.offersLooks = looks != nil
        voice = QuietVoice(
            ordinary: segmenter.parameters.speechPeak, faintest: segmenter.parameters.speechPeak / 10
        )
    }

    /// Immediately detaches all sinks so any queued frames on `queue` emit
    /// nothing after this take is cancelled, aborted, or superseded.
    func close() {
        lock.withLock {
            detached = true
            sink = nil
            liveSink = nil
        }
    }

    /// Where completed segments go. Absent means "do not segment at all", which
    /// is the behaviour every existing caller gets for free.
    /// Refused if this attachment is closed or bound to a session at admission.
    func setSink(_ sink: (@Sendable ([Float]) -> Void)?) {
        lock.withLock {
            if sink != nil, detached || boundAtInit { return }
            self.sink = sink
        }
    }

    /// Where both committed segments and speculative end-of-speech events go.
    /// Refused if this attachment is closed or bound to a session at admission.
    func setLiveSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) {
        lock.withLock {
            if sink != nil, detached || boundAtInit { return }
            self.liveSink = sink
        }
    }

    /// Where a reading that begins at a pause gets its sound, when the finished
    /// take will be read from another one than it is heard with: the take may
    /// end with that reading. Only the start of a take is asked for; after a
    /// piece has left, the take stays as it is heard.
    func setEarlySound(_ sound: @escaping @Sendable (_ heard: [Float]) -> [Float]?) {
        lock.withLock { earlySound = sound }
    }

    /// Where every piece that leaves gets its sound, and the pauses behind the first one.
    func setPieces(_ joining: any PieceJoining) {
        lock.withLock { self.joining = joining }
        queue.sync { stretches = AimedPieces.places }
    }

    /// A piece as it is to be read.
    ///
    /// - Parameter stays: false for a pause that may not be the end of anything.
    private func sound(of heard: [Float], from start: Int, stays: Bool) -> [Float] {
        let (early, joining) = lock.withLock { (earlySound, self.joining) }
        // Up to here the take may still be joined as a whole.
        if start == 0, !stays, let better = early?(heard), better.count == heard.count { return better }
        return joining?.piece(heard, from: start, stays: stays) ?? heard
    }

    /// The take is joined up to `end` for good, in time for the key. Whoever reads ahead
    /// gets that sound once the take is too long to be joined as a whole after all.
    ///
    /// - Parameter isLeaving: a piece ends there, and the rest is joined without it.
    private func handOnJoined(until end: Int, isLeaving: Bool = false) {
        let (joining, liveSink) = lock.withLock { (self.joining, self.liveSink) }
        guard let joining, end > joined, joined >= pendingStart, end - pendingStart <= pending.count else { return }
        let sound = joining.piece(Array(pending[(joined - pendingStart)..<(end - pendingStart)]), from: joined, stays: true)
        guard isLeaving || consumed > 0 || pendingStart + pending.count > AimedPieces.longest else { return }
        liveSink?(.joined(samples: sound, baseOffset: joined))
        joined = end
    }

    private var hasSink: Bool { lock.withLock { !detached && (sink != nil || liveSink != nil) } }

    /// Called inside the sequenced lossless commit, on the audio thread.
    ///
    /// Returns immediately. The array is retained, not copied: it is already
    /// owned by the caller's turn and nothing mutates it afterwards.
    func submit(_ samples: [Float]) {
        guard hasSink, !samples.isEmpty else { return }
        queue.async { [self] in ingest(samples) }
    }

    private func ingest(_ samples: [Float]) {
        guard !closed, !lock.withLock({ detached }) else { return }
        var peak = unshownPeak
        for value in samples { peak = max(peak, abs(value)) }

        pending.append(contentsOf: samples)
        unshownCount += samples.count
        unshownPeak = peak
        guard unshownCount >= CaptureBlock.minimumSamples else { return }
        let count = unshownCount
        unshownCount = 0
        unshownPeak = 0
        // Only a contiguous prefix can leave in primary segments. Never
        // promote a helper cut in speech, or count retired audio as decoded.
        let complete = pendingStart == consumed
        let paused = complete && segmenter.isSpeculativeActive
        let event = complete ? segmenter.observeEvent(peak: peak, count: count) : .none
        offerLook(peak: peak, count: count, unless: event, paused: paused)
        quietest?.hear(pending.suffix(count))
        places?.hear(pending.suffix(count))
        stretches?.hear(pending.suffix(count))
        if places != nil, quietest != nil { unended.samples += pending.suffix(count) }
        pass(event)
        endUnbrokenSpeech()
        streamUnbrokenSpeech()
        while let stretch = stretches?.ended() { handOnJoined(until: stretch.upperBound) }

        // Keep a full search window, including any overlap for the next
        // stretch. Move it in batches, off the audio thread.
        if pending.count > 2 * QuietestPlace.longest {
            if complete, segmenter.isSpeculativeActive { pass(.cancelSpeculative) }
            pendingStart += pending.count - QuietestPlace.longest
            pending = Array(pending.suffix(QuietestPlace.longest))
        }
    }

    private func pass(_ event: SpeechSegmenter.Event) {
        switch event {
        case .none:
            return
        case let .startSpeculative(endOffset):
            // After an unbroken valley cut the next decode needs `overlapTail`
            // prepended so its words splice cleanly across the seam; do not
            // emit a zero-overlap speculative snapshot from that seam.
            guard overlapTail.isEmpty else { return }
            guard endOffset > 0, endOffset <= pending.count else { return }
            guard let liveSink = lock.withLock({ self.liveSink }) else { return }
            let snapshot = sound(of: Array(pending[0..<endOffset]), from: consumed, stays: false)
            liveSink(.startSpeculative(samples: snapshot, baseOffset: consumed))
        case .cancelSpeculative:
            let liveSink = lock.withLock { self.liveSink }
            liveSink?(.cancelSpeculative)
        case let .commit(cut):
            // A cut can only be offered for audio already in `pending`, because the
            // segmenter counts exactly the frames handed to it.
            guard cut > 0, cut <= pending.count else { return }

            let baseOffset = consumed
            let segment = sound(of: Array(pending[0..<cut]), from: consumed, stays: true)
            handOnJoined(until: consumed + cut, isLeaving: true)
            pending = Array(pending.dropFirst(cut))
            consumed += cut
            pendingStart = consumed
            quietest?.paused(at: consumed)
            places?.paused(at: consumed)
            stretches?.paused(at: consumed)
            forget(before: consumed)

            let (sink, liveSink) = lock.withLock { (self.sink, self.liveSink) }
            sink?(segment)
            if streamsUnbrokenSpeech, !overlapTail.isEmpty {
                let overlap = overlapTail.count
                let combined = overlapTail + segment
                overlapTail = []
                liveSink?(.commitOverlapped(
                    samples: combined,
                    baseOffset: baseOffset,
                    coreCount: segment.count,
                    overlap: overlap,
                    endedUnbroken: false
                ))
            } else {
                overlapTail = []
                liveSink?(.commit(segment))
            }
        }
    }

    private func endUnbrokenSpeech() {
        while let stretch = quietest?.ended() {
            guard let liveSink = lock.withLock({ self.liveSink }) else { continue }
            // It begins at or after the last cut, so all of it still waits here,
            // or was kept when the first one took it.
            let samples = places == nil
                ? Array(pending[(stretch.lowerBound - pendingStart)..<(stretch.upperBound - pendingStart)])
                : Array(unended.samples[(stretch.lowerBound - unended.start)..<(stretch.upperBound - unended.start)])
            let sound = sound(of: samples, from: stretch.lowerBound, stays: true)
            liveSink(.unbroken(samples: sound, baseOffset: stretch.lowerBound))
            forget(before: stretch.upperBound)
        }
    }

    private func forget(before cut: Int) {
        guard cut > unended.start, places != nil else { return }
        unended = (cut, Array(unended.samples.dropFirst(cut - unended.start)))
    }

    private func streamUnbrokenSpeech() {
        guard pendingStart + pending.count >= streamsFrom else { return }
        while let stretch = places?.ended() {
            guard let liveSink = lock.withLock({ self.liveSink }) else { return }
            let end = stretch.upperBound - consumed
            guard pendingStart == consumed, stretch.lowerBound == consumed, end > 0, end <= pending.count else { continue }
            let core = sound(of: Array(pending[0..<end]), from: consumed, stays: true)
            handOnJoined(until: stretch.upperBound, isLeaving: true)
            let overlap = overlapTail.count, samples = overlapTail + core
            pending.removeFirst(end)
            consumed += end
            pendingStart = consumed
            segmenter.consumeExternally(end)
            overlapTail = Array(samples.suffix(OverlappedStreamPolicy.overlap))
            liveSink(.commitOverlapped(
                samples: samples, baseOffset: stretch.lowerBound, coreCount: end, overlap: overlap, endedUnbroken: true
            ))
        }
    }

    /// Turns live looks on or off during a running take. When turned on with
    /// unspent speech already waiting (e.g. a person points while speaking or
    /// during a Spacebar pause), emits one look right away.
    func setLiveLooks(_ parameters: LiveLooks.Parameters?) {
        queue.async { [self] in
            guard !closed, !lock.withLock({ detached }) else { return }
            guard let parameters else {
                offersLooks = false
                return
            }
            if looks.parameters != parameters {
                looks = looks.with(parameters: parameters)
            }
            let wasOffering = offersLooks
            offersLooks = true
            guard !wasOffering else { return }
            let complete = pendingStart == consumed
            let paused = complete && segmenter.isSpeculativeActive
            let waiting = pendingStart + pending.count - consumed
            if looks.lookNow(waiting: waiting, allowed: !paused) {
                emitLook()
            }
        }
    }

    /// Offers the last seconds of unbroken speech to be read. A pause and a
    /// piece are read from what the take recognizes for itself.
    ///
    /// Nothing is offered while the answer of a pause stands. The take may end
    /// with that answer, and the engine is then asked how single words of it
    /// sounded: after a look it would answer about other sound.
    private func offerLook(peak: Float, count: Int, unless event: SpeechSegmenter.Event, paused: Bool) {
        let limit = voice.limit(hearing: peak, for: Double(count) / 16_000)
        switch event {
        case .startSpeculative, .commit:
            looks.spent()
        case .none, .cancelSpeculative:
            let waiting = pendingStart + pending.count - consumed
            let isTime = looks.hear(
                speech: peak >= limit, count: count, waiting: waiting, allowed: offersLooks && !paused
            )
            if isTime { emitLook() }
        }
    }

    private func emitLook() {
        guard let liveSink = lock.withLock({ self.liveSink }) else { return }
        let start = max(0, pending.count - Self.lookReach)
        liveSink(.look(samples: Array(pending[start...]), baseOffset: pendingStart + start))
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
            if !closed, pendingStart == consumed,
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

import Foundation

/// Pure coordinator around a `ThreeMicLiveSession` (`ore_mics_live`) that:
/// 1. Feeds raw multi-channel blocks into the causal live joiner and raises
///    each emitted 16 kHz sample to one-microphone loudness (`ThreeMicSettings.raised`).
/// 2. Keeps a tiny fixed-capacity 16 kHz mono reference ring (16 KB) matching
///    `ore_mics_live`'s exact 48->16 kHz decimation phase so that if the joiner
///    reports an error mid-take, or the stream format changes, the un-emitted
///    <= 96 ms tail is bridged seamlessly onto one microphone with zero gap,
///    zero click, and zero doubled stretch.
/// 3. Flushes only the final <= 96 ms overlap-add tail at key release or device
///    handoff, never exceeding the exact 16 kHz input length.
/// 4. Tracks a bounded rolling window (<= 512 KB) for Voice Lock FDDT marks
///    so 10-minute takes stay strictly bounded in memory and external marks
///    already computed by the voice cleaner are never recomputed.
public struct ThreeMicLiveStream: Sendable {
    public enum FallbackReason: Sendable, Equatable {
        case joinerError
        case formatMismatch
        case deviceFallback
    }

    public enum ProcessResult: Sendable, Equatable {
        /// Raised 16 kHz mono samples ready to commit (empty during initial 96 ms pre-roll).
        case samples([Float])
        /// Input buffer had a different sample rate or channel count than the
        /// opened live joiner. `bridge` holds all remaining raised samples up to
        /// right before this buffer; `seamAnchor` is non-nil only on the
        /// transition buffer so the caller arms `FallbackSeam` exactly once.
        case formatMismatchFallback(bridge: [Float], seamAnchor: Float?)
    }

    /// Click-free raised-cosine boundary smoother (4 ms at 16 kHz) applied once
    /// at the first one-microphone block after a fallback transition.
    public struct FallbackSeam: Sendable, Equatable {
        public static let fadeSamples = 64

        private var pendingAnchor: Float?

        public init() {}

        public var isArmed: Bool { pendingAnchor != nil }

        public mutating func arm(lastSample: Float?) {
            if let lastSample, lastSample.isFinite {
                pendingAnchor = lastSample
            } else {
                pendingAnchor = nil
            }
        }

        public mutating func disarm() {
            pendingAnchor = nil
        }

        public mutating func smooth(_ samples: inout [Float]) {
            guard let anchor = pendingAnchor, !samples.isEmpty else { return }
            pendingAnchor = nil
            let n = min(Self.fadeSamples, samples.count)
            for i in 0..<n {
                let weight = 0.5 * (1.0 - Float(cos(.pi * Double(i + 1) / Double(n + 1))))
                let target = samples[i].isFinite ? samples[i] : 0
                samples[i] = anchor * (1.0 - weight) + target * weight
            }
        }
    }

    /// Fixed-capacity circular buffer holding the most recent raised 16 kHz
    /// reference-channel samples (16 KB) to bridge the <= 96 ms algorithmic
    /// latency window if the live joiner errors mid-take.
    public struct RefRing: Sendable {
        public static let defaultCapacity = 4_096

        public let capacity: Int
        private var storage: [Float]
        private var head = 0
        public private(set) var count = 0

        public init(capacity: Int = RefRing.defaultCapacity) {
            precondition(capacity > 0)
            self.capacity = capacity
            self.storage = [Float](repeating: 0, count: capacity)
        }

        public mutating func push(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            if samples.count >= capacity {
                let tailStart = samples.count - capacity
                for i in 0..<capacity {
                    storage[i] = samples[tailStart + i]
                }
                head = 0
                count = capacity
                return
            }
            let first = min(samples.count, capacity - head)
            for i in 0..<first {
                storage[head + i] = samples[i]
            }
            let rest = samples.count - first
            for i in 0..<rest {
                storage[i] = samples[first + i]
            }
            head = (head + samples.count) % capacity
            count = min(capacity, count + samples.count)
        }

        public func suffix(_ requested: Int) -> [Float] {
            let n = min(max(0, requested), count)
            guard n > 0 else { return [] }
            var out = [Float](repeating: 0, count: n)
            let start = (head - n + capacity) % capacity
            let first = min(n, capacity - start)
            for i in 0..<first {
                out[i] = storage[start + i]
            }
            let rest = n - first
            for i in 0..<rest {
                out[first + i] = storage[i]
            }
            return out
        }

        public mutating func reset() {
            head = 0
            count = 0
        }
    }

    /// Stateful 45-tap Blackman-windowed 7.2 kHz 3:1 decimator matching
    /// `ore_mics.c`'s `mics_fir3_init` and `dec_phase` (0, 1, 2) exactly.
    public struct Decimator48To16: Sendable {
        private static let tapsCount = 45
        private static let ringMask = 63
        private static let ringSize = 64

        private static let taps: [Float] = {
            var h = [Float](repeating: 0, count: tapsCount)
            var sum = 0.0
            let fc = 7200.0 / 48000.0
            for k in 0..<tapsCount {
                let m = Double(k - 22)
                let s = m == 0 ? (2.0 * fc) : (sin(2.0 * .pi * fc * m) / (.pi * m))
                let w = 0.42
                    - 0.50 * cos(2.0 * .pi * Double(k) / 44.0)
                    + 0.08 * cos(4.0 * .pi * Double(k) / 44.0)
                let v = s * w
                h[k] = Float(v)
                sum += v
            }
            let inv = Float(1.0 / sum)
            for k in 0..<tapsCount { h[k] *= inv }
            return h
        }()

        private let channels: Int
        private var history: [[Float]]
        private var writePos = 0
        private var phase = 0

        public init(channels: Int) {
            let clamped = max(1, channels)
            self.channels = clamped
            self.history = Array(repeating: [Float](repeating: 0, count: Self.ringSize), count: clamped)
        }

        public mutating func pushInterleaved(
            _ samples: UnsafeBufferPointer<Float>,
            frames: Int,
            refChannel: Int
        ) -> [Float] {
            guard frames > 0, samples.count >= frames * channels else { return [] }
            let ref = (0..<channels).contains(refChannel) ? refChannel : 0
            let expected = (phase + frames) / 3
            var out: [Float] = []
            out.reserveCapacity(expected)
            let h = Self.taps

            for i in 0..<frames {
                let base = i * channels
                for c in 0..<channels {
                    let v = samples[base + c]
                    history[c][writePos] = v.isFinite ? v : 0
                }
                phase += 1
                if phase == 3 {
                    phase = 0
                    var acc: Float = 0
                    for k in 0..<Self.tapsCount {
                        acc += h[k] * history[ref][(writePos - k) & Self.ringMask]
                    }
                    out.append(acc)
                }
                writePos = (writePos + 1) & Self.ringMask
            }
            return out
        }

        public mutating func pushPlanar(_ planar: [[Float]], refChannel: Int) -> [Float] {
            guard planar.count == channels, let frames = planar.first?.count, frames > 0 else { return [] }
            let ref = (0..<channels).contains(refChannel) ? refChannel : 0
            let expected = (phase + frames) / 3
            var out: [Float] = []
            out.reserveCapacity(expected)
            let h = Self.taps

            for i in 0..<frames {
                for c in 0..<channels {
                    let v = planar[c][i]
                    history[c][writePos] = v.isFinite ? v : 0
                }
                phase += 1
                if phase == 3 {
                    phase = 0
                    var acc: Float = 0
                    for k in 0..<Self.tapsCount {
                        acc += h[k] * history[ref][(writePos - k) & Self.ringMask]
                    }
                    out.append(acc)
                }
                writePos = (writePos + 1) & Self.ringMask
            }
            return out
        }
    }

    /// Bounded rolling window of joined 16 kHz audio for Voice Lock FDDT
    /// supervision. Stays <= 512 KB regardless of take length (10+ minutes) and
    /// deduplicates steps already pushed by external sources (e.g. VoiceCleaner).
    public struct MarkWindow: Sendable {
        /// 80 ms per Voice Lock FDDT step at 16 kHz.
        public static let stepSamples = 1_280
        /// Maximum retained samples (8 s = 100 steps = 512 KB).
        public static let maxSamples = 128_000
        /// Slide amount when exceeding `maxSamples` (4 s = 50 exact steps).
        public static let slideDropSamples = 64_000
        /// Wait at least 1.0 s before the first self-requested Voice Lock lookup.
        public static let firstRequestSamples = 16_000
        /// Ask roughly every 1.0 s (12 steps = 0.96 s) when uncovered by external marks.
        public static let requestStepSamples = 15_360

        private var samples: [Float] = []
        private var baseStep = 0
        private var totalAppended = 0
        public private(set) var pushedSteps = 0
        private var lastRequestedSteps = 0
        private var inFlight = false

        public init() {}

        public var retainedSamples: Int { samples.count }

        public mutating func append(_ chunk: [Float]) {
            guard !chunk.isEmpty else { return }
            samples.append(contentsOf: chunk)
            totalAppended += chunk.count
            if samples.count > Self.maxSamples {
                let excess = samples.count - Self.maxSamples
                let blocks = (excess + Self.slideDropSamples - 1) / Self.slideDropSamples
                let drop = min(blocks * Self.slideDropSamples, samples.count)
                let alignedDrop = (drop / Self.stepSamples) * Self.stepSamples
                if alignedDrop > 0 {
                    samples.removeFirst(alignedDrop)
                    baseStep += alignedDrop / Self.stepSamples
                }
            }
        }

        public mutating func nextRequest() -> (baseStep: Int, samples: [Float])? {
            guard !inFlight, totalAppended >= Self.firstRequestSamples else { return nil }
            let availableSteps = totalAppended / Self.stepSamples
            let coveredSteps = max(pushedSteps, lastRequestedSteps)
            let minGapSteps = Self.requestStepSamples / Self.stepSamples
            guard availableSteps - coveredSteps >= minGapSteps, !samples.isEmpty else { return nil }
            inFlight = true
            lastRequestedSteps = availableSteps
            return (baseStep, samples)
        }

        public mutating func finishRequest(
            baseStep: Int,
            fddt: [Float]?
        ) -> (firstStep: Int, rows: [Float])? {
            inFlight = false
            return filterNewRows(firstStep: baseStep, fddt: fddt)
        }

        public mutating func filterNewRows(
            firstStep: Int,
            fddt: [Float]?
        ) -> (firstStep: Int, rows: [Float])? {
            guard firstStep >= 0, let fddt, !fddt.isEmpty,
                  fddt.count.isMultiple(of: 4),
                  fddt.allSatisfy(\.isFinite) else {
                return nil
            }
            let totalSteps = fddt.count / 4
            let endStep = firstStep + totalSteps
            let startStep = max(firstStep, pushedSteps)
            guard endStep > startStep else { return nil }
            let offset = (startStep - firstStep) * 4
            let rows = Array(fddt[offset..<(totalSteps * 4)])
            pushedSteps = endStep
            return (firstStep: startStep, rows: rows)
        }

        public mutating func clear() {
            samples.removeAll(keepingCapacity: false)
            inFlight = false
        }
    }

    public let takeID: DictationSessionID
    public let sampleRate: Int
    public let channels: Int
    public private(set) var isUsingJoiner: Bool
    public private(set) var inputSamples16k = 0
    public private(set) var emittedSamples16k = 0
    public private(set) var fallbackReason: FallbackReason?
    public var fallbackSeam = FallbackSeam()
    public var markWindow = MarkWindow()

    private var session: (any ThreeMicLiveSession)?
    private var decimator: Decimator48To16?
    private var refRing: RefRing
    private var refChannel = 0
    public private(set) var lastEmittedSample: Float?
    /// Latest raised 16 kHz raw reference chunk extracted on the most recent
    /// `processInterleaved`/`processPlanar` call, available from the very first
    /// buffer so the listening bar wakes on raw sound without waiting 192 ms.
    public private(set) var lastRawReference16k: [Float] = []
    private var isFinished = false
    /// The first microphone over the start that is joined again, and where the joined
    /// sound gives way to it.
    private var firstMicrophone: [Float] = []
    private var way = ThreeMicGivingWay()
    private var room = ThreeMicRoom()
    /// The most recent window controls the live tail.
    private var isWhispered = false
    /// Earliest window that heard a whisper in the retained start. Once it
    /// slides, a later window can no longer speak for those first words.
    private var whisperedStart: Int?
    /// The recorder checks this before flushing a handoff. Even when the
    /// tail is whispered, the preceding sound (or a pending flush) may be
    /// joined. Only a full one-microphone replacement clears that provenance.
    public private(set) var isSoundJoined = false
    /// Whether `lookBack` gives the joined sound, or that of the first microphone.
    public var joinsAgain: Bool { joinsAgain(first: firstMicrophone.count) }

    private func joinsAgain(first count: Int) -> Bool {
        guard room.isLoud, count > 0 else { return false }
        guard let whisperedStart else { return true }
        return whisperedStart > (count - 1) / MarkWindow.stepSamples
    }

    /// Before a pause or the end is read: is the room loud by now? Then `lookBack` joins.
    public mutating func settleRoom() { room.settle() }
    /// The same for the whole take: `flushForTakeEnd` asks for it.
    public private(set) var lookedBackAtEnd: [Float]?
    /// Whether this take saw any app-generated pause seam.
    private var hadPause = false
    /// One-shot in-memory enroller populated only when the take ended unbroken,
    /// unpaused, quiet, and non-whispered with at least 1.5 s of audio.
    public private(set) var quietDirectionEnroller: ThreeMicQuietDirectionEnroller?

    public var refRingRetainedCount: Int { refRing.count }

    public init(
        session: any ThreeMicLiveSession,
        takeID: DictationSessionID = DictationSessionID(),
        refRingCapacity: Int = RefRing.defaultCapacity
    ) {
        self.takeID = takeID
        self.sampleRate = session.sampleRate
        self.channels = session.channels
        self.session = session
        self.isUsingJoiner = true
        self.decimator = session.sampleRate == 48_000 ? Decimator48To16(channels: session.channels) : nil
        self.refRing = RefRing(capacity: max(refRingCapacity, session.latencySamples16k + 1_024))
    }

    public mutating func processInterleaved(
        _ samples: UnsafeBufferPointer<Float>,
        frames: Int,
        sampleRate incomingRate: Int,
        channels incomingChannels: Int,
        isPause: Bool = false
    ) -> ProcessResult {
        guard !isFinished else {
            lastRawReference16k = []
            return .samples([])
        }
        guard frames > 0 else {
            lastRawReference16k = []
            return .samples([])
        }
        guard incomingRate == sampleRate, incomingChannels == channels,
              samples.count >= frames * channels else {
            lastRawReference16k = []
            return handleFormatMismatch()
        }

        if !isUsingJoiner {
            let healthy = pickHealthyInterleavedChannel(samples, frames: frames, preferred: refChannel)
            if healthy != refChannel {
                fallbackSeam.arm(lastSample: lastEmittedSample)
                refChannel = healthy
            }
            var out = extractRaised16kInterleaved(samples, frames: frames, refChannel: refChannel)
            lastRawReference16k = out
            fallbackSeam.smooth(&out)
            inputSamples16k += out.count
            emittedSamples16k += out.count
            if let last = out.last { lastEmittedSample = last }
            return .samples(out)
        }

        guard let session else {
            isUsingJoiner = false
            lastRawReference16k = []
            return .samples([])
        }

        let inputBefore = inputSamples16k
        if let rawJoined = session.processInterleaved(samples, frames: frames),
           rawJoined.allSatisfy(\.isFinite) {
            let st = session.stats()
            if (0..<channels).contains(st.refChannel) {
                refChannel = st.refChannel
            }
            let healthyRef = pickHealthyInterleavedChannel(samples, frames: frames, preferred: refChannel)
            let refRaised = extractRaised16kInterleaved(samples, frames: frames, refChannel: healthyRef)
            return .samples(emit(rawJoined, beside: refRaised, isPause: isPause))
        }

        // Joiner reported an error mid-take: bridge the un-emitted <= 96 ms gap
        // from refRing, append this buffer's raised reference channel, and smooth
        // the transition so there is no gap, click, or doubled stretch.
        let healthy = pickHealthyInterleavedChannel(samples, frames: frames, preferred: refChannel)
        refChannel = healthy
        let refRaised = extractRaised16kInterleaved(samples, frames: frames, refChannel: refChannel)
        lastRawReference16k = refRaised
        return recoverFromJoinerError(inputBefore: inputBefore, currentRaised: refRaised)
    }

    public mutating func processPlanar(
        _ planar: [[Float]],
        sampleRate incomingRate: Int,
        isPause: Bool = false
    ) -> ProcessResult {
        guard !isFinished else {
            lastRawReference16k = []
            return .samples([])
        }
        guard let frames = planar.first?.count, frames > 0 else {
            lastRawReference16k = []
            return .samples([])
        }
        guard incomingRate == sampleRate,
              planar.count == channels,
              planar.allSatisfy({ $0.count == frames }) else {
            lastRawReference16k = []
            return handleFormatMismatch()
        }

        if !isUsingJoiner {
            let healthy = pickHealthyPlanarChannel(planar, preferred: refChannel)
            if healthy != refChannel {
                fallbackSeam.arm(lastSample: lastEmittedSample)
                refChannel = healthy
            }
            var out = extractRaised16kPlanar(planar, refChannel: refChannel)
            lastRawReference16k = out
            fallbackSeam.smooth(&out)
            inputSamples16k += out.count
            emittedSamples16k += out.count
            if let last = out.last { lastEmittedSample = last }
            return .samples(out)
        }

        guard let session else {
            isUsingJoiner = false
            lastRawReference16k = []
            return .samples([])
        }

        let inputBefore = inputSamples16k
        if let rawJoined = session.processPlanar(planar),
           rawJoined.allSatisfy(\.isFinite) {
            let st = session.stats()
            if (0..<channels).contains(st.refChannel) {
                refChannel = st.refChannel
            }
            let healthyRef = pickHealthyPlanarChannel(planar, preferred: refChannel)
            let refRaised = extractRaised16kPlanar(planar, refChannel: healthyRef)
            return .samples(emit(rawJoined, beside: refRaised, isPause: isPause))
        }

        let healthy = pickHealthyPlanarChannel(planar, preferred: refChannel)
        refChannel = healthy
        let refRaised = extractRaised16kPlanar(planar, refChannel: refChannel)
        lastRawReference16k = refRaised
        return recoverFromJoinerError(inputBefore: inputBefore, currentRaised: refRaised)
    }

    private mutating func emit(
        _ joined: [Float],
        beside recorded: [Float],
        isPause: Bool
    ) -> [Float] {
        // The pause gate inserts zeros to keep the clocks aligned. The 48 kHz
        // filter must advance, but its remaining taps are not part of a pause.
        let reference = isPause ? [Float](repeating: 0, count: recorded.count) : recorded
        if isPause { hadPause = true }
        // What the joiner still held, and the block that came in just now.
        let beside = refRing.suffix(max(0, inputSamples16k - emittedSamples16k)) + reference
        lastRawReference16k = reference
        refRing.push(reference)
        if !reference.isEmpty { isSoundJoined = true }
        inputSamples16k += reference.count
        let remaining = ThreeMicLookBack.most - firstMicrophone.count
        if remaining > 0 {
            // The same start must decide the room, independent of the final buffer's size.
            let kept = reference.count > remaining ? Array(reference.prefix(remaining)) : reference
            firstMicrophone += kept
            // A pause the app generated tells us nothing about the room.
            if !isPause { room.hear(kept) }
        }

        let out = way.next(joined.map(ThreeMicSettings.raised), beside: Array(beside.prefix(joined.count)), always: isWhispered)
        emittedSamples16k += out.count
        if let last = out.last { lastEmittedSample = last }
        markWindow.append(out)
        return out
    }

    /// What `ThreeMicLookBack` asks for of the joiner's first `samples`, raised, or
    /// `nil` once the take isn't the joiner's alone. For a reading that begins at a pause.
    public func lookBack(of samples: Int) -> [Float]? {
        guard !isFinished, isUsingJoiner, let session, samples > 0, samples <= inputSamples16k else { return nil }
        return lookBack(of: samples, in: session)
    }

    private func lookBack(of samples: Int, in session: any ThreeMicLiveSession) -> [Float]? {
        let count = ThreeMicLookBack.count(of: samples)
        guard count > 0, count <= firstMicrophone.count else { return nil }
        guard joinsAgain(first: count) else { return Array(firstMicrophone[..<count]) }
        guard let again = session.joinedAgain(first: count), again.count == count,
              again.allSatisfy(\.isFinite) else { return nil }
        var way = ThreeMicGivingWay()
        return way.next(again.map(ThreeMicSettings.raised), beside: Array(firstMicrophone[..<count]))
    }

    /// Flushes only the buffered <= 96 ms tail at key release.
    public mutating func flushForTakeEnd() -> [Float] {
        guard !isFinished else { return [] }
        isFinished = true
        markWindow.clear()
        guard isUsingJoiner, let session else {
            self.session = nil
            isUsingJoiner = false
            return []
        }
        self.session = nil
        isUsingJoiner = false
        let tail = drainTail(from: session)
        settleRoom()
        lookedBackAtEnd = lookBack(of: inputSamples16k, in: session)
        if !hadPause,
           fallbackReason == nil,
           !room.isLoud,
           !isWhispered,
           whisperedStart == nil,
           firstMicrophone.count >= 24_000 {
            quietDirectionEnroller = ThreeMicQuietDirectionEnroller(generationChecked: { generation in
                session.enrollQuietOwnerDirection(expectedGeneration: generation)
            })
        }
        return tail
    }

    /// Flushes the buffered <= 96 ms tail when handing off mid-take to a new
    /// one-microphone device (headset plugged in, device switch, active call),
    /// and arms `fallbackSeam` so the incoming stream joins without a click.
    public mutating func flushForDeviceFallback() -> [Float] {
        guard !isFinished else { return [] }
        markWindow.clear()
        guard isUsingJoiner, let session else {
            fallbackSeam.arm(lastSample: lastEmittedSample)
            return []
        }
        self.session = nil
        isUsingJoiner = false
        fallbackReason = .deviceFallback
        quietDirectionEnroller?.discard()
        quietDirectionEnroller = nil
        let flushed = drainTail(from: session)
        fallbackSeam.arm(lastSample: lastEmittedSample)
        return flushed
    }

    public mutating func smoothFallbackEntry(_ samples: inout [Float]) {
        fallbackSeam.smooth(&samples)
        if let last = samples.last { lastEmittedSample = last }
    }

    /// Supplies a single Voice Lock owner-presence mark directly to the live joiner.
    /// Drops any mark belonging to a different take.
    @discardableResult
    public mutating func pushMark(
        for take: DictationSessionID? = nil,
        startSample16k: Int64,
        endSample16k: Int64,
        ownerProbability: Float
    ) -> Bool {
        if let take, take != takeID { return false }
        guard !isFinished, isUsingJoiner, let session else { return false }
        return session.pushMark(
            startSample16k: startSample16k,
            endSample16k: endSample16k,
            ownerProbability: ownerProbability
        )
    }

    /// Forwards Voice Lock FDDT rows already computed elsewhere (e.g. VoiceCleaner)
    /// into the live joiner, dropping foreign takes and deduplicating steps.
    @discardableResult
    public mutating func pushExternalFDDT(
        for take: DictationSessionID? = nil,
        firstStep: Int,
        fddt: [Float]
    ) -> Bool {
        if let take, take != takeID { return false }
        guard !isFinished, isUsingJoiner, let session else { return false }
        guard let fresh = markWindow.filterNewRows(firstStep: firstStep, fddt: fddt) else { return false }
        return session.pushFDDT(firstStep: fresh.firstStep, fddt: fresh.rows)
    }

    /// Returns a bounded slice of joined 16 kHz audio when the joiner needs
    /// Voice Lock marks not yet supplied externally.
    public mutating func nextMarkRequest() -> (baseStep: Int, samples: [Float])? {
        guard !isFinished, isUsingJoiner else { return nil }
        return markWindow.nextRequest()
    }

    /// Completes an async Voice Lock FDDT request and pushes any newly covered
    /// steps, dropping results from a foreign take.
    @discardableResult
    public mutating func completeMarkRequest(
        for take: DictationSessionID? = nil,
        baseStep: Int,
        marks: ThreeMicMarks?
    ) -> Bool {
        if let take, take != takeID { return false }
        // A Voice Lock task can pass its cancellation check just before the flush.
        // Its reply must never relabel a finished or handed-off take as a whisper.
        guard !isFinished, isUsingJoiner, let session else { return false }
        if let marks, baseStep >= 0 {
            isWhispered = marks.isWhispered
            if baseStep <= (ThreeMicLookBack.most - 1) / MarkWindow.stepSamples,
               baseStep <= (whisperedStart ?? Int.max) {
                whisperedStart = marks.isWhispered ? baseStep : nil
            }
        }
        guard let fresh = markWindow.finishRequest(baseStep: baseStep, fddt: marks?.rows) else {
            return false
        }
        return session.pushFDDT(firstStep: fresh.firstStep, fddt: fresh.rows)
    }

    /// Releases the joiner and bounded buffers immediately on abort/cancel.
    public mutating func close() {
        isFinished = true
        isUsingJoiner = false
        session = nil
        lastRawReference16k = []
        firstMicrophone = []
        lookedBackAtEnd = nil
        quietDirectionEnroller?.discard()
        quietDirectionEnroller = nil
        markWindow.clear()
        refRing.reset()
        fallbackSeam.disarm()
    }

    // MARK: - Helpers

    private mutating func handleFormatMismatch() -> ProcessResult {
        markWindow.clear()
        if isUsingJoiner, let session {
            self.session = nil
            isUsingJoiner = false
            fallbackReason = .formatMismatch
            let bridge = drainTail(from: session)
            let anchor = bridge.last ?? lastEmittedSample
            fallbackSeam.arm(lastSample: anchor)
            return .formatMismatchFallback(bridge: bridge, seamAnchor: anchor)
        }
        fallbackReason = fallbackReason ?? .formatMismatch
        return .formatMismatchFallback(bridge: [], seamAnchor: nil)
    }

    private mutating func recoverFromJoinerError(
        inputBefore: Int,
        currentRaised: [Float]
    ) -> ProcessResult {
        isUsingJoiner = false
        session = nil
        fallbackReason = .joinerError
        markWindow.clear()

        let gap = max(0, inputBefore - emittedSamples16k)
        var combined = refRing.suffix(gap)
        combined.append(contentsOf: currentRaised)
        fallbackSeam.arm(lastSample: lastEmittedSample)
        fallbackSeam.smooth(&combined)

        inputSamples16k = inputBefore + currentRaised.count
        emittedSamples16k += combined.count
        if let last = combined.last { lastEmittedSample = last }
        return .samples(combined)
    }

    private mutating func drainTail(from session: any ThreeMicLiveSession) -> [Float] {
        let remaining = max(0, inputSamples16k - emittedSamples16k)
        guard remaining > 0 else {
            _ = session.flush()
            return []
        }
        if let rawTail = session.flush(), rawTail.allSatisfy(\.isFinite) {
            let trimmed = rawTail.count > remaining ? Array(rawTail.prefix(remaining)) : rawTail
            var raised = way.next(
                trimmed.map(ThreeMicSettings.raised),
                beside: Array(refRing.suffix(remaining).prefix(trimmed.count)),
                always: isWhispered
            )
            if raised.count < remaining {
                let missing = remaining - raised.count
                var fill = refRing.suffix(missing)
                var seam = FallbackSeam()
                seam.arm(lastSample: raised.last ?? lastEmittedSample)
                seam.smooth(&fill)
                raised.append(contentsOf: fill)
            }
            emittedSamples16k += raised.count
            if let last = raised.last { lastEmittedSample = last }
            return raised
        }

        // Flush failed: bridge cleanly from refRing without gap or click.
        var bridge = refRing.suffix(remaining)
        var seam = FallbackSeam()
        seam.arm(lastSample: lastEmittedSample)
        seam.smooth(&bridge)
        emittedSamples16k += bridge.count
        if let last = bridge.last { lastEmittedSample = last }
        return bridge
    }

    private mutating func extractRaised16kInterleaved(
        _ samples: UnsafeBufferPointer<Float>,
        frames: Int,
        refChannel: Int
    ) -> [Float] {
        if decimator != nil {
            let dec = decimator!.pushInterleaved(samples, frames: frames, refChannel: refChannel)
            return dec.map(ThreeMicSettings.raised)
        }
        let ref = (0..<channels).contains(refChannel) ? refChannel : 0
        var out = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            let v = samples[i * channels + ref]
            out[i] = ThreeMicSettings.raised(v.isFinite ? v : 0)
        }
        return out
    }

    private mutating func extractRaised16kPlanar(
        _ planar: [[Float]],
        refChannel: Int
    ) -> [Float] {
        if decimator != nil {
            let dec = decimator!.pushPlanar(planar, refChannel: refChannel)
            return dec.map(ThreeMicSettings.raised)
        }
        let ref = (0..<channels).contains(refChannel) ? refChannel : 0
        return planar[ref].map { ThreeMicSettings.raised($0.isFinite ? $0 : 0) }
    }

    /// Sounds like a microphone, and not clipped. Asked of every channel by itself:
    /// a knock beside one of them would make the others look dead.
    private static func isAlive(_ peak: Float) -> Bool { peak >= 1e-4 && peak < 0.985 }

    private func pickHealthyInterleavedChannel(
        _ samples: UnsafeBufferPointer<Float>,
        frames: Int,
        preferred: Int
    ) -> Int {
        let pref = (0..<channels).contains(preferred) ? preferred : 0
        var peaks = [Float](repeating: 0, count: channels)
        let strideStep = max(1, frames / 256)
        var i = 0
        while i < frames {
            let base = i * channels
            for c in 0..<channels {
                let v = samples[base + c]
                if v.isFinite {
                    let av = abs(v)
                    if av > peaks[c] { peaks[c] = av }
                }
            }
            i += strideStep
        }
        if let first = peaks.firstIndex(where: Self.isAlive) { return first }
        let best = peaks.max() ?? 0
        if best <= 1e-7 || peaks[pref] >= 2e-3 * best {
            return pref
        }
        return peaks.indices.max(by: { peaks[$0] < peaks[$1] }) ?? pref
    }

    private func pickHealthyPlanarChannel(
        _ planar: [[Float]],
        preferred: Int
    ) -> Int {
        let pref = (0..<channels).contains(preferred) ? preferred : 0
        let frames = planar[0].count
        var peaks = [Float](repeating: 0, count: channels)
        let strideStep = max(1, frames / 256)
        var i = 0
        while i < frames {
            for c in 0..<channels {
                let v = planar[c][i]
                if v.isFinite {
                    let av = abs(v)
                    if av > peaks[c] { peaks[c] = av }
                }
            }
            i += strideStep
        }
        if let first = peaks.firstIndex(where: Self.isAlive) { return first }
        let best = peaks.max() ?? 0
        if best <= 1e-7 || peaks[pref] >= 2e-3 * best {
            return pref
        }
        return peaks.indices.max(by: { peaks[$0] < peaks[$1] }) ?? pref
    }
}

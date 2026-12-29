import Foundation

/// Pure routing decision when the system default audio input or stream format
/// changes during an active three-microphone take (or its one-microphone
/// continuation after a mid-take handoff).
public enum ThreeMicRouteChangeAction: Sendable, Equatable {
    /// Routing still resolves to the same alive, format-compatible input: keep
    /// recording on it without reopening (zero gap).
    case keepCurrentInput
    /// Routing still targets the same physical device, but its format changed
    /// (for example a call took Voice Processing): reopen on the same device
    /// in the one-microphone path.
    case reopenSameDevice
    /// Routing switched to another usable device (AirPods, headset, USB/audio
    /// interface, or returning to built-in microphones): drain and flush the
    /// joiner once (if still active), close it, and continue the same take on
    /// the new device in the one-microphone path.
    case switchToOneMic
    /// No usable device is available to continue recording: preserve what was
    /// recorded and mark the take interrupted for Retry.
    case preserveAsInterrupted
}

public enum ThreeMicRouteChangePolicy {
    public static func evaluate(
        currentDevice: UInt32,
        resolvedDevice: UInt32?,
        isCurrentInputUsable: Bool,
        isResolvedDeviceUsable: Bool = true
    ) -> ThreeMicRouteChangeAction {
        if resolvedDevice == currentDevice {
            return isCurrentInputUsable ? .keepCurrentInput : .reopenSameDevice
        }
        if let resolvedDevice, resolvedDevice != 0, isResolvedDeviceUsable {
            return .switchToOneMic
        }
        return .preserveAsInterrupted
    }
}

/// Pure retry/timeout schedule when reopening a microphone mid-take after a
/// device or format change.
///
/// Attempt 0 runs immediately with zero delay so the happy-path seam is never
/// longer than one microphone today. If the new device transiently fails to
/// open while Core Audio finishes switching routes (e.g. AirPods HFP bring-up
/// or USB unplug falling back to built-in), bounded short backoffs retry until
/// the one-microphone startup deadline expires.
public struct CaptureReopenSchedule: Sendable, Equatable {
    /// Total time allowed to open and start the replacement device before
    /// giving up and preserving the take for Retry (matches the one-microphone
    /// Bluetooth startup budget in `CaptureStreamHealth.Thresholds.standard`).
    public let deadline: Duration
    /// Delays waited *before* each retry after an immediate failed attempt.
    public let retryDelays: [Duration]

    public init(
        deadline: Duration = .milliseconds(4_500),
        retryDelays: [Duration] = [
            .milliseconds(50),
            .milliseconds(100),
            .milliseconds(200),
            .milliseconds(400),
            .milliseconds(600),
        ]
    ) {
        self.deadline = max(.zero, deadline)
        self.retryDelays = retryDelays
    }

    public static let standard = CaptureReopenSchedule()

    /// Delay to wait before `retryIndex` (`0` = first retry after initial
    /// attempt), given `elapsed` since the reopen began, or `nil` when no
    /// retries or time remain.
    public func nextRetryDelay(retryIndex: Int, elapsed: Duration) -> Duration? {
        guard retryIndex >= 0, retryIndex < retryDelays.count else { return nil }
        let remaining = deadline - elapsed
        guard remaining > .zero else { return nil }
        let requested = retryDelays[retryIndex]
        return requested < remaining ? requested : nil
    }
}

/// Keeps one monotonic 16 kHz timeline across mid-take device changes.
///
/// Tracks the host-clock end time of the last audio delivered by the previous
/// input. When the replacement input delivers its first buffer after a handoff:
/// - If `startHostSeconds > seamAnchorHostSeconds`, returns the exact count of
///   16 kHz digital-silence samples to insert (clamped to `maxGapSeconds`) so
///   a real gap in time stays a gap of silence of the same length.
/// - If `startHostSeconds < seamAnchorHostSeconds`, returns how many leading
///   16 kHz samples of the new buffer overlap already-committed audio so they
///   are trimmed and two devices never overlap in time.
/// - If either side lacks valid host timestamps, inserts zero silence and trims
///   nothing, keeping synchronous/untimed test doubles bit-exact.
public struct ThreeMicSeamClock: Sendable, Equatable {
    public struct Alignment: Sendable, Equatable {
        /// Digital silence samples at 16 kHz to commit before the new buffer
        /// (after passing through `CapturePauseLedger` at `silenceStartHostSeconds`).
        public let leadingSilenceSamples: Int
        /// Host-clock start of the silence gap, for exact pause-ledger splitting.
        public let silenceStartHostSeconds: Double?
        /// Leading samples of the incoming 16 kHz buffer that overlap the
        /// previous device and must be dropped.
        public let trimLeadingSamples: Int

        public static let none = Alignment(
            leadingSilenceSamples: 0,
            silenceStartHostSeconds: nil,
            trimLeadingSamples: 0
        )

        public init(
            leadingSilenceSamples: Int,
            silenceStartHostSeconds: Double?,
            trimLeadingSamples: Int
        ) {
            self.leadingSilenceSamples = leadingSilenceSamples
            self.silenceStartHostSeconds = silenceStartHostSeconds
            self.trimLeadingSamples = trimLeadingSamples
        }
    }

    public static let defaultMaxGapSeconds: Double = 10.0

    public let sampleRate: Double
    public let maxGapSeconds: Double
    public private(set) var lastEndHostSeconds: Double?
    public private(set) var isAwaitingPostSeamBuffer = false
    private var seamAnchorHostSeconds: Double?

    public init(
        sampleRate: Double = 16_000,
        maxGapSeconds: Double = ThreeMicSeamClock.defaultMaxGapSeconds
    ) {
        self.sampleRate = max(1, sampleRate)
        self.maxGapSeconds = max(0, maxGapSeconds)
    }

    public mutating func reset() {
        lastEndHostSeconds = nil
        isAwaitingPostSeamBuffer = false
        seamAnchorHostSeconds = nil
    }

    /// Records the host-clock span covered by a delivered input buffer
    /// (whether admitted as speech, silence seam, or skipped while paused).
    public mutating func recordDelivered(
        startHostSeconds: Double?,
        durationSeconds: Double
    ) {
        guard let start = startHostSeconds, start.isFinite,
              durationSeconds.isFinite, durationSeconds > 0 else {
            return
        }
        let end = start + durationSeconds
        lastEndHostSeconds = lastEndHostSeconds.map { max($0, end) } ?? end
    }

    /// Freezes the pre-seam end host timestamp after the previous input has
    /// completely drained and flushed, right before opening the next device.
    public mutating func markSeamOpened() {
        seamAnchorHostSeconds = lastEndHostSeconds
        isAwaitingPostSeamBuffer = (seamAnchorHostSeconds != nil)
    }

    /// Computes gap-silence / overlap-trim alignment for an incoming 16 kHz
    /// buffer from the replacement input, advancing the clock to the buffer's
    /// end once the seam boundary has been crossed.
    public mutating func alignPostSeamBuffer(
        startHostSeconds: Double?,
        sampleCount16k: Int
    ) -> Alignment {
        guard sampleCount16k > 0 else { return .none }
        let duration = Double(sampleCount16k) / sampleRate

        guard isAwaitingPostSeamBuffer else {
            recordDelivered(startHostSeconds: startHostSeconds, durationSeconds: duration)
            return .none
        }

        guard let anchor = seamAnchorHostSeconds,
              let start = startHostSeconds,
              start.isFinite else {
            isAwaitingPostSeamBuffer = false
            seamAnchorHostSeconds = nil
            recordDelivered(startHostSeconds: startHostSeconds, durationSeconds: duration)
            return .none
        }

        let delta = start - anchor
        if delta > 0 {
            isAwaitingPostSeamBuffer = false
            seamAnchorHostSeconds = nil
            let clamped = min(delta, maxGapSeconds)
            let gapSamples = Int((clamped * sampleRate).rounded())
            recordDelivered(startHostSeconds: start, durationSeconds: duration)
            if gapSamples > 0 {
                return Alignment(
                    leadingSilenceSamples: gapSamples,
                    silenceStartHostSeconds: anchor,
                    trimLeadingSamples: 0
                )
            }
            return .none
        }

        if delta < 0 {
            let overlapSamples = Int(((-delta) * sampleRate).rounded())
            if overlapSamples >= sampleCount16k {
                // Entire buffer is earlier than (or ends exactly at) the pre-seam
                // end time: drop it completely and keep waiting for a buffer that
                // crosses `anchor`.
                return Alignment(
                    leadingSilenceSamples: 0,
                    silenceStartHostSeconds: nil,
                    trimLeadingSamples: sampleCount16k
                )
            }
            isAwaitingPostSeamBuffer = false
            seamAnchorHostSeconds = nil
            recordDelivered(startHostSeconds: start, durationSeconds: duration)
            return Alignment(
                leadingSilenceSamples: 0,
                silenceStartHostSeconds: nil,
                trimLeadingSamples: overlapSamples
            )
        }

        isAwaitingPostSeamBuffer = false
        seamAnchorHostSeconds = nil
        recordDelivered(startHostSeconds: start, durationSeconds: duration)
        return .none
    }
}

/// Bounded cold-start pre-roll captured from the Voice Processing activation
/// tap at key-down while Core Audio switches the built-in array from 1 ch to
/// raw 3 ch.
///
/// Once the raw 3-channel HAL stream delivers its first cycle at
/// `halStartHostSeconds` (or when a short take ends before HAL starts),
/// `takeNonOverlappingPrefix(beforeHostSeconds:)` returns only the strictly
/// earlier 16 kHz mono samples so the first word at key-down is never lost.
public final class ThreeMicColdStartPreRoll: @unchecked Sendable {
    public struct Chunk: Sendable {
        public let samples16k: [Float]
        public let startHostSeconds: Double?

        public init(samples16k: [Float], startHostSeconds: Double?) {
            self.samples16k = samples16k
            self.startHostSeconds = startHostSeconds
        }
    }

    public struct Snapshot: Sendable, Equatable {
        public let samples16k: [Float]
        public let firstHostSeconds: Double?
        /// What no microphone heard in between. It is silence in `samples16k`.
        public let missingSeconds: Double

        public init(samples16k: [Float], firstHostSeconds: Double?, missingSeconds: Double = 0) {
            self.samples16k = samples16k
            self.firstHostSeconds = firstHostSeconds
            self.missingSeconds = missingSeconds
        }
    }

    public static let defaultMaxSamples16k = 16_000

    private let lock = NSLock()
    private let maxSamples16k: Int
    private var chunks: [Chunk] = []
    private var totalSamples = 0
    private var sealed = false
    private let source: (@Sendable (_ beforeHostSeconds: Double?) -> Snapshot)?
    private var onMissing: (@Sendable (_ seconds: Double) -> Void)?

    public init(maxSamples16k: Int = ThreeMicColdStartPreRoll.defaultMaxSamples16k) {
        self.maxSamples16k = max(1, maxSamples16k)
        source = nil
    }

    /// For another microphone that listened from the press on and hands over what
    /// it heard when it is asked, once.
    public init(from source: @escaping @Sendable (_ beforeHostSeconds: Double?) -> Snapshot) {
        maxSamples16k = 1
        self.source = source
    }

    /// Told how much of the beginning no microphone heard, if any.
    public func setOnMissing(_ onMissing: @escaping @Sendable (_ seconds: Double) -> Void) {
        lock.withLock { self.onMissing = onMissing }
    }

    public var isSealed: Bool {
        lock.withLock { sealed }
    }

    public func append(samples16k: [Float], startHostSeconds: Double?) {
        guard !samples16k.isEmpty else { return }
        lock.withLock {
            guard !sealed else { return }
            let remaining = maxSamples16k - totalSamples
            guard remaining > 0 else { return }
            let kept = samples16k.count <= remaining ? samples16k : Array(samples16k.prefix(remaining))
            chunks.append(Chunk(samples16k: kept, startHostSeconds: startHostSeconds))
            totalSamples += kept.count
        }
    }

    /// Downsamples raw mono samples from `sampleRate` to 16 kHz and appends
    /// them without requiring an `AVAudioConverter`.
    public func appendRawMono(
        _ samples: [Float],
        sampleRate: Double,
        startHostSeconds: Double?
    ) {
        guard !samples.isEmpty, sampleRate > 0 else { return }
        let rate = Int(sampleRate.rounded())
        let resampled: [Float]
        if rate == 16_000 {
            resampled = samples
        } else if rate == 48_000 {
            let n16 = samples.count / 3
            guard n16 > 0 else { return }
            var out = [Float](repeating: 0, count: n16)
            for i in 0..<n16 {
                let base = i * 3
                out[i] = (samples[base] + samples[base + 1] + samples[base + 2]) / 3.0
            }
            resampled = out
        } else {
            let n16 = Int((Double(samples.count) * 16_000.0 / sampleRate).rounded(.down))
            guard n16 > 0 else { return }
            var out = [Float](repeating: 0, count: n16)
            let step = sampleRate / 16_000.0
            for i in 0..<n16 {
                let pos = Double(i) * step
                let idx = Int(pos)
                let frac = Float(pos - Double(idx))
                let a = idx < samples.count ? samples[idx] : 0
                let b = (idx + 1) < samples.count ? samples[idx + 1] : a
                out[i] = a + frac * (b - a)
            }
            resampled = out
        }
        append(samples16k: resampled, startHostSeconds: startHostSeconds)
    }

    /// Seals pre-roll once and returns all non-overlapping 16 kHz samples
    /// strictly before `halStartHostSeconds` (or all buffered samples when
    /// `halStartHostSeconds` is `nil`).
    public func takeNonOverlappingPrefix(beforeHostSeconds halStartHostSeconds: Double?) -> Snapshot {
        let (isFirst, taken, onMissing): (Bool, [Chunk], (@Sendable (Double) -> Void)?) = lock.withLock {
            guard !sealed else { return (false, [], nil) }
            sealed = true
            defer {
                chunks.removeAll(keepingCapacity: false)
                totalSamples = 0
            }
            return (true, chunks, self.onMissing)
        }
        if let source {
            guard isFirst else { return Snapshot(samples16k: [], firstHostSeconds: nil) }
            let heard = source(halStartHostSeconds)
            if heard.missingSeconds > 0 { onMissing?(heard.missingSeconds) }
            return heard
        }
        guard !taken.isEmpty else { return Snapshot(samples16k: [], firstHostSeconds: nil) }
        var out: [Float] = []
        var firstHost: Double?
        for chunk in taken {
            guard !chunk.samples16k.isEmpty else { continue }
            if let cutoff = halStartHostSeconds, cutoff.isFinite,
               let start = chunk.startHostSeconds, start.isFinite {
                guard start < cutoff else { break }
                let end = start + Double(chunk.samples16k.count) / 16_000.0
                if end <= cutoff {
                    if firstHost == nil { firstHost = start }
                    out.append(contentsOf: chunk.samples16k)
                } else {
                    let keep = max(0, min(chunk.samples16k.count, Int(((cutoff - start) * 16_000.0).rounded())))
                    if keep > 0 {
                        if firstHost == nil { firstHost = start }
                        out.append(contentsOf: chunk.samples16k.prefix(keep))
                    }
                    break
                }
            } else {
                if firstHost == nil { firstHost = chunk.startHostSeconds }
                out.append(contentsOf: chunk.samples16k)
            }
        }
        return Snapshot(samples16k: out, firstHostSeconds: firstHost)
    }

    public func discard() {
        lock.withLock {
            sealed = true
            chunks.removeAll(keepingCapacity: false)
            totalSamples = 0
        }
    }
}

/// Routes live Voice Lock FDDT marks strictly to the take that produced them.
///
/// Registration, delivery, and cleanup all carry the take's `DictationSessionID`:
/// - Late marks from an older take are dropped even after a newer take registers.
/// - Late cleanup from an older take never unregisters a newer take.
/// - A strictly older or already-unregistered take can never register over a
///   newer take.
public final class ThreeMicLiveMarkRouter: @unchecked Sendable {
    public typealias Consumer = @Sendable (_ firstStep: Int, _ fddt: [Float]) -> Void

    private let lock = NSLock()
    private var activeTake: DictationSessionID?
    private var consumer: Consumer?
    private var latestTake: DictationSessionID?
    private var closedTakes: [DictationSessionID] = []

    public init() {}

    /// Registers `consumer` for `take`. Returns `false` if `take` is older than
    /// the latest take or was already unregistered.
    @discardableResult
    public func register(
        take: DictationSessionID,
        consumer: @escaping Consumer
    ) -> Bool {
        lock.withLock {
            if closedTakes.contains(take) { return false }
            if let latestTake, take < latestTake { return false }
            latestTake = take
            activeTake = take
            self.consumer = consumer
            return true
        }
    }

    /// Unregisters only if `take` is still the active take; never disturbs a
    /// newer take.
    public func unregister(take: DictationSessionID) {
        lock.withLock {
            if latestTake.map({ take > $0 }) ?? true {
                latestTake = take
            }
            if !closedTakes.contains(take) {
                closedTakes.append(take)
                if closedTakes.count > 16 { closedTakes.removeFirst() }
            }
            guard activeTake == take else { return }
            activeTake = nil
            consumer = nil
        }
    }

    /// Delivers `fddt` only if `take` matches the currently registered take.
    @discardableResult
    public func deliver(
        for take: DictationSessionID,
        firstStep: Int = 0,
        fddt: [Float]
    ) -> Bool {
        guard firstStep >= 0, !fddt.isEmpty else { return false }
        let target: Consumer? = lock.withLock {
            guard activeTake == take else { return nil }
            return consumer
        }
        guard let target else { return false }
        target(firstStep, fddt)
        return true
    }

    public var currentTake: DictationSessionID? {
        lock.withLock { activeTake }
    }
}

/// One shared seal coordinating input drain, single live-joiner flush, append,
/// and recording close across device replacement (`reopen`), key release
/// (`freeze`), technical keep (`contain` / cancelled freeze), and destructive
/// abort (`abort`).
///
/// Guarantees:
/// 1. At most one caller ever executes the live-joiner flush + append step.
/// 2. If replacement has claimed flush + append when release arrives, release
///    suspends asynchronously until replacement finishes appending the tail
///    BEFORE closing PCM admission.
/// 3. Once release, keep, or abort marks the take closing, replacement never
///    closes the joiner and never installs a new microphone input.
/// 4. On technical keep, the joiner is transferred to recovery and flushed once
///    into the saved stream before snapshotting or closing.
public final class ThreeMicTakeSeal: @unchecked Sendable {
    public enum FlushReason: Sendable, Equatable {
        case deviceFallback
        case takeEnd
        case technicalRecovery
    }

    public enum ClaimOutcome: Sendable, Equatable {
        /// This caller won sole ownership of flushing + appending the live joiner.
        /// It MUST call `finishFlush()` when flush + append complete.
        case execute
        /// Another caller already completed flush + append (or take was aborted).
        case alreadyDone
        /// The take is already closing/closed for release, keep, or abort;
        /// replacement must exit without touching the joiner or opening a new mic.
        case takeClosed
    }

    private enum FlushPhase {
        case idle
        case flushing(FlushReason)
        case done
        case aborted
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let lock = NSLock()
    private var phase: FlushPhase = .idle
    private var takeClosedForEnd = false
    private var flushWaiters: [Waiter] = []

    public init() {}

    /// Marks the take as ending (release, technical keep, or abort). From this
    /// point on, replacement cannot claim a new flush or open a replacement mic.
    public func markTakeClosing() {
        lock.withLock {
            takeClosedForEnd = true
        }
    }

    public var isTakeClosed: Bool {
        lock.withLock { takeClosedForEnd }
    }

    public var isFlushComplete: Bool {
        lock.withLock {
            switch phase {
            case .done, .aborted: return true
            case .idle, .flushing: return false
            }
        }
    }

    /// Synchronous claim for the blocking reopen lane after the old input has
    /// stopped and drained.
    public func claimForDeviceFallback() -> ClaimOutcome {
        lock.withLock {
            if takeClosedForEnd { return .takeClosed }
            switch phase {
            case .idle:
                phase = .flushing(.deviceFallback)
                return .execute
            case .flushing, .done, .aborted:
                return .alreadyDone
            }
        }
    }

    /// Async claim for release (`takeEnd`) or technical recovery
    /// (`technicalRecovery`).
    ///
    /// Always marks `takeClosedForEnd = true`. If replacement is currently
    /// flushing and appending, suspends until `finishFlush()` fires, then
    /// returns `.alreadyDone` so the caller closes/snapshots strictly AFTER the
    /// appended tail has landed.
    public func claimOrWaitForFlush(reason: FlushReason) async -> ClaimOutcome {
        enum Step {
            case outcome(ClaimOutcome)
            case wait
        }
        let step: Step = lock.withLock {
            if reason != .deviceFallback {
                takeClosedForEnd = true
            }
            switch phase {
            case .idle:
                if reason == .deviceFallback, takeClosedForEnd {
                    return .outcome(.takeClosed)
                }
                phase = .flushing(reason)
                return .outcome(.execute)
            case .flushing:
                return .wait
            case .done, .aborted:
                return .outcome(.alreadyDone)
            }
        }
        switch step {
        case let .outcome(result):
            return result
        case .wait:
            await waitForActiveFlush()
            return lock.withLock {
                switch phase {
                case .idle:
                    phase = .flushing(reason)
                    return .execute
                case .flushing, .done, .aborted:
                    return .alreadyDone
                }
            }
        }
    }

    /// Completes the active flush + append step and wakes all async waiters.
    public func finishFlush() {
        let waiters: [Waiter] = lock.withLock {
            if case .flushing = phase {
                phase = .done
            }
            let waiting = flushWaiters
            flushWaiters.removeAll(keepingCapacity: false)
            return waiting
        }
        for waiter in waiters {
            waiter.continuation.resume(returning: true)
        }
    }

    /// Destructive abort (Escape / cancel): closes the take without blocking.
    /// Returns `true` if no flush is currently executing so the caller should
    /// immediately close the joiner itself.
    @discardableResult
    public func abort() -> Bool {
        let (shouldCloseNow, waiters): (Bool, [Waiter]) = lock.withLock {
            takeClosedForEnd = true
            let closeNow: Bool
            switch phase {
            case .idle:
                phase = .aborted
                closeNow = true
            case .flushing:
                phase = .aborted
                closeNow = false
            case .done, .aborted:
                closeNow = false
            }
            let waiting = flushWaiters
            flushWaiters.removeAll(keepingCapacity: false)
            return (closeNow, waiting)
        }
        for waiter in waiters {
            waiter.continuation.resume(returning: false)
        }
        return shouldCloseNow
    }

    /// Suspends until an in-flight flush completes, or returns `false` if
    /// cancelled.
    @discardableResult
    public func waitForActiveFlush() async -> Bool {
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediate: Bool? = lock.withLock {
                    switch phase {
                    case .flushing:
                        if Task.isCancelled { return false }
                        flushWaiters.append(Waiter(id: waiterID, continuation: continuation))
                        return nil
                    case .done:
                        return true
                    case .idle, .aborted:
                        return false
                    }
                }
                if let immediate {
                    continuation.resume(returning: immediate)
                }
            }
        } onCancel: {
            let removed: Waiter? = lock.withLock {
                guard let idx = flushWaiters.firstIndex(where: { $0.id == waiterID }) else {
                    return nil
                }
                return flushWaiters.remove(at: idx)
            }
            removed?.continuation.resume(returning: false)
        }
    }
}

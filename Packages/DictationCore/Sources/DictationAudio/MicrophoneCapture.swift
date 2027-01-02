// Xcode 16 does not know yet that AVAudioFormat and AVAudioConverter are Sendable.
import Accelerate
@preconcurrency import AVFoundation
import DictationCore
import Foundation
import os

struct FrozenPCM: Sendable {
    let samples: [Float]?
    let totalSamples: Int
    let firstFrameAt: ContinuousClock.Instant?
    /// `true` means foreground cancellation won before the one and only PCM
    /// snapshot was handed off. A bounded recovery task must claim it later.
    /// A normal (even empty or disk-only) freeze is already the sole snapshot
    /// owner and must never ask the buffer for a second, empty snapshot.
    fileprivate let recoverySnapshotPending: Bool

    init(
        samples: [Float]?,
        totalSamples: Int,
        firstFrameAt: ContinuousClock.Instant?,
        recoverySnapshotPending: Bool = false
    ) {
        self.samples = samples
        self.totalSamples = totalSamples
        self.firstFrameAt = firstFrameAt
        self.recoverySnapshotPending = recoverySnapshotPending
    }
}

/// A frame gets its ordering identity before conversion starts. `sampleTime`
/// is comparable only with other valid timestamps produced by the same tap;
/// `ingressSequence` remains the total-order fallback for the whole session.
struct RecordingPCMFrame: Sendable {
    fileprivate let ingressSequence: UInt64
    fileprivate let sampleTime: AVAudioFramePosition?
}

/// Retains the converter-owned array without copying any previously captured
/// audio. Nodes are immutable after construction, so a detached freeze
/// snapshot can be flattened without holding the callback lock.
private final class RecordingPCMChunk: @unchecked Sendable {
    let frame: RecordingPCMFrame
    let samples: [Float]
    let next: RecordingPCMChunk?
    private let onRelease: (@Sendable () -> Void)?

    init(
        frame: RecordingPCMFrame,
        samples: [Float],
        next: RecordingPCMChunk?,
        onRelease: (@Sendable () -> Void)? = nil
    ) {
        self.frame = frame
        self.samples = samples
        self.next = next
        self.onRelease = onRelease
    }

    deinit { onRelease?() }
}

private struct RecordingPCMStorageSnapshot: Sendable {
    let head: RecordingPCMChunk?
    /// Keeps an overflowed/discarded chain alive until this off-callback
    /// snapshot is released. Dropping thousands of nodes from `append` would
    /// otherwise turn the cap transition into an O(n) real-time operation.
    let deferredReleaseHead: RecordingPCMChunk?
    let retainedSampleCount: Int
    let totalSamples: Int
    let firstFrameAt: ContinuousClock.Instant?
    let onFlatten: (@Sendable () -> Void)?

    /// Runs only from `freeze()` after the real-time callback barrier has
    /// resumed. This is the sole allocation/copy of the full recognition PCM.
    func flatten() -> FrozenPCM {
        guard let head, retainedSampleCount > 0 else {
            return FrozenPCM(
                samples: nil,
                totalSamples: totalSamples,
                firstFrameAt: firstFrameAt
            )
        }
        onFlatten?()

        var chunks: [RecordingPCMChunk] = []
        var cursor: RecordingPCMChunk? = head
        while let chunk = cursor {
            chunks.append(chunk)
            cursor = chunk.next
        }
        // Linked-list prepend stores newest chunks first; reverse so equal
        // `ingressSequence` chunks preserve exact append (disk) order.
        chunks.reverse()

        chunks.sort {
            $0.frame.ingressSequence < $1.frame.ingressSequence
        }
        // Timestamps are usable only if every callback belongs to one valid,
        // monotonic tap timeline. If AVFAudio ever presents an incomparable or
        // reset timeline, ingress is also the order used by the lossless WAV
        // commit, so PCM and recovery bytes remain identical.
        let sampleTimes = chunks.compactMap(\.frame.sampleTime)
        let timestampsAreComparable = sampleTimes.count == chunks.count
            && zip(sampleTimes, sampleTimes.dropFirst()).allSatisfy { $0 <= $1 }
        if timestampsAreComparable {
            chunks.sort { left, right in
                guard let leftTime = left.frame.sampleTime,
                      let rightTime = right.frame.sampleTime,
                      leftTime != rightTime else {
                    return left.frame.ingressSequence < right.frame.ingressSequence
                }
                return leftTime < rightTime
            }
        }

        var samples: [Float] = []
        samples.reserveCapacity(retainedSampleCount)
        for chunk in chunks {
            samples.append(contentsOf: chunk.samples)
        }
        precondition(samples.count == retainedSampleCount)
        return FrozenPCM(
            samples: samples,
            totalSamples: totalSamples,
            firstFrameAt: firstFrameAt
        )
    }
}

/// Strong references detached by destructive abort. Keeping this value alive
/// until a utility worker receives it prevents ARC from recursively releasing
/// thousands of immutable chunks on the capture actor.
private struct RecordingPCMDiscardedStorage: Sendable {
    let chunkHead: RecordingPCMChunk?
    let deferredReleaseHead: RecordingPCMChunk?
    let recoverySnapshot: RecordingPCMStorageSnapshot?

    var isEmpty: Bool {
        chunkHead == nil && deferredReleaseHead == nil && recoverySnapshot == nil
    }
}

/// Exactly one process-wide utility task releases destructively abandoned PCM
/// chains. New aborts coalesce into its pending batch instead of spawning one
/// task per Escape. The worker performs no I/O or external callbacks, so it
/// cannot inherit the permanently executing AVFAudio callback that retained
/// the old `RecordingPCMBuffer`.
final class RecordingPCMDiscardReleaseContainment: @unchecked Sendable {
    static let shared = RecordingPCMDiscardReleaseContainment()

    private let lock = NSLock()
    private var pending: [RecordingPCMDiscardedStorage] = []
    private var isDraining = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var activeDrainCount = 0
    private var maximumObservedDrainCount = 0

    fileprivate func submit(_ storage: RecordingPCMDiscardedStorage) {
        guard !storage.isEmpty else { return }
        let shouldLaunch: Bool = lock.withLock {
            pending.append(storage)
            guard !isDraining else { return false }
            isDraining = true
            activeDrainCount += 1
            maximumObservedDrainCount = max(maximumObservedDrainCount, activeDrainCount)
            return true
        }
        if shouldLaunch {
            Task.detached(priority: .utility) { [self] in drain() }
        }
    }

    private func drain() {
        while true {
            let batch: [RecordingPCMDiscardedStorage] = lock.withLock {
                guard !pending.isEmpty else { return [] }
                let batch = pending
                pending.removeAll(keepingCapacity: true)
                return batch
            }
            guard !batch.isEmpty else {
                let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                    // `submit` cannot observe false between this transition and
                    // its own lock acquisition, so no storage can be stranded.
                    isDraining = false
                    activeDrainCount -= 1
                    precondition(activeDrainCount == 0)
                    let waiters = idleWaiters
                    idleWaiters.removeAll(keepingCapacity: false)
                    return waiters
                }
                for waiter in waiters { waiter.resume() }
                return
            }
            // Merely reaching the end of this scope drops the batch and every
            // historical chunk on this utility executor, never on capture/RT.
            withExtendedLifetime(batch) {}
        }
    }

    func waitUntilIdle() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if !isDraining, pending.isEmpty {
                lock.unlock()
                continuation.resume()
            } else {
                idleWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    var maximumConcurrentDrains: Int {
        lock.withLock { maximumObservedDrainCount }
    }
}

/// AVAudioNode documents that tap callbacks may run off-main, but does not
/// promise that a stateful `AVAudioConverter` is never entered concurrently.
/// Tokens are issued before conversion, then this zero-queue sequencer admits
/// exactly one conversion-and-lossless-commit turn at a time in session order.
/// Waiting occurs only when AVFAudio has already overlapped callbacks; the
/// common path is uncontended and never allocates or copies historical audio.
final class RecordingTapConversionSequencer: @unchecked Sendable {
    private let condition = NSCondition()
    private var nextSequence: UInt64 = 0
    private var isConverting = false
    private var isCancelled = false

    func perform<T>(
        frame: RecordingPCMFrame,
        _ conversion: () throws -> T
    ) throws -> T {
        condition.lock()
        while !isCancelled,
              (isConverting || frame.ingressSequence != nextSequence) {
            condition.wait()
        }
        guard !isCancelled else {
            condition.unlock()
            throw CancellationError()
        }
        isConverting = true
        condition.unlock()

        defer {
            condition.lock()
            isConverting = false
            nextSequence &+= 1
            condition.broadcast()
            condition.unlock()
        }
        return try conversion()
    }

    /// Releases callbacks waiting behind a converter that belongs to an
    /// abandoned session. The currently executing AVAudioConverter call is not
    /// force-cancelled; its later commit remains fenced to old session state.
    func cancelPending() {
        condition.lock()
        isCancelled = true
        condition.broadcast()
        condition.unlock()
    }
}

/// The UI notification is actor-hopped and may arrive after a stop has already
/// detached this session. Record conversion corruption synchronously in the
/// callback so the freeze barrier can never publish partial PCM as success.
final class RecordingCaptureFailureLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var failure: AudioCaptureError?

    /// Returns true only for the first fatal error in this session.
    @discardableResult
    func record(_ error: AudioCaptureError) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil else { return false }
        failure = error
        return true
    }

    var recordedFailure: AudioCaptureError? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }
}

struct RecordingWriterCloseReservation: Sendable, Hashable {
    fileprivate let id: UUID
}

/// Globally bounds every production writer descriptor across live, fsync, and
/// close/abandon states. One close may execute and one N+1 writer may remain
/// live or pending; while both slots stay occupied capture is memory-only.
final class RecordingWriterCloseContainment: @unchecked Sendable {
    typealias Operation = @Sendable () -> Void

    /// Longer than at a gate (`RecordingGate.patience`): the sound is in memory meanwhile, and nobody's words
    /// wait for its file. A busy disk has taken five seconds to close one.
    static let patience: Duration = .seconds(8)

    private struct Job: Sendable {
        let reservation: RecordingWriterCloseReservation
        let operation: Operation
    }

    static let shared = RecordingWriterCloseContainment()

    private let lock = NSLock()
    private let maximumOutstanding: Int
    private var waiting: [UUID] = []
    private var reservations: Set<RecordingWriterCloseReservation> = []
    private var inlineOperations: Set<RecordingWriterCloseReservation> = []
    private var active: Job?
    private var pending: Job?

    init(maximumOutstanding: Int = 2) {
        precondition(maximumOutstanding >= 1)
        self.maximumOutstanding = maximumOutstanding
    }

    func reserve() -> RecordingWriterCloseReservation? { reserve(for: nil) }

    private func reserve(for turn: UUID?) -> RecordingWriterCloseReservation? {
        lock.withLock {
            guard waiting.first == turn, occupiedCountLocked < maximumOutstanding else { return nil }
            let reservation = RecordingWriterCloseReservation(id: UUID())
            reservations.insert(reservation)
            return reservation
        }
    }

    /// Whoever comes while the two takes before are still closing their files waits for one of them. Giving up
    /// at once cost a take its sound in History, and one that goes on for over five minutes ended there.
    /// Nil: neither got done, or the file isn't wanted any more.
    func reserveInTurn(
        within patience: Duration = RecordingWriterCloseContainment.patience,
        while isWanted: @Sendable () -> Bool = { true }
    ) async -> RecordingWriterCloseReservation? {
        let end = ContinuousClock.now + patience
        // The next poll can belong to a newer take. Keep the order across sleeps,
        // and give up the place on cancellation and timeout as well as success.
        let turn = UUID()
        lock.withLock { waiting.append(turn) }
        defer { lock.withLock { waiting.removeAll { $0 == turn } } }
        while !Task.isCancelled, isWanted() {
            if let reservation = reserve(for: turn) { return reservation }
            guard ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(5))) != nil else { return nil }
        }
        return nil
    }

    func release(_ reservation: RecordingWriterCloseReservation) {
        lock.withLock {
            precondition(reservations.remove(reservation) != nil)
        }
    }

    func submit(
        reservation: RecordingWriterCloseReservation,
        operation: @escaping Operation
    ) {
        let job = Job(reservation: reservation, operation: operation)
        let shouldLaunch: Bool = lock.withLock {
            precondition(reservations.remove(reservation) != nil)
            if active == nil {
                active = job
                return true
            }
            precondition(pending == nil, "writer close containment reservation exceeded")
            pending = job
            return false
        }
        if shouldLaunch { launch(job) }
    }

    func perform<T>(
        reservation: RecordingWriterCloseReservation,
        _ operation: () throws -> T
    ) rethrows -> T {
        lock.withLock {
            precondition(reservations.remove(reservation) != nil)
            precondition(inlineOperations.insert(reservation).inserted)
        }
        defer {
            lock.withLock {
                precondition(inlineOperations.remove(reservation) != nil)
            }
        }
        return try operation()
    }

    private var occupiedCountLocked: Int {
        reservations.count
            + inlineOperations.count
            + (active == nil ? 0 : 1)
            + (pending == nil ? 0 : 1)
    }

    private func launch(_ job: Job) {
        Task.detached(priority: .utility) { [self] in
            job.operation()
            finished(job)
        }
    }

    private func finished(_ job: Job) {
        let next: Job? = lock.withLock {
            guard active?.reservation == job.reservation else { return nil }
            let next = pending
            active = next
            pending = nil
            return next
        }
        if let next { launch(next) }
    }
}

/// Exactly-once ownership for an opened production WAV descriptor. Every exit
/// path either synchronizes inline under its global reservation or hands one
/// bounded abandon job to the close containment.
final class ManagedRecordingWriter: @unchecked Sendable {
    let writer: WAVWriter

    private let lock = NSLock()
    private let containment: RecordingWriterCloseContainment
    private var reservation: RecordingWriterCloseReservation?

    init(
        writer: WAVWriter,
        reservation: RecordingWriterCloseReservation,
        containment: RecordingWriterCloseContainment = .shared
    ) {
        self.writer = writer
        self.reservation = reservation
        self.containment = containment
    }

    func scheduleAbandon(deleteURL: URL? = nil) {
        if let deleteURL { RecordingFileDisposer.shared.submit(deleteURL) }
        guard let reservation = claimReservation() else { return }
        let writer = writer
        containment.submit(reservation: reservation) {
            writer.abandonForRecovery()
        }
    }

    func synchronizeAndClose() throws {
        guard let reservation = claimReservation() else {
            throw WAVWriter.Failure.notOpen
        }
        try containment.perform(reservation: reservation) {
            try writer.synchronizeAndClose()
        }
    }

    private func claimReservation() -> RecordingWriterCloseReservation? {
        lock.withLock {
            defer { reservation = nil }
            return reservation
        }
    }
}

enum RecordingWriterOpenResult: Sendable {
    case opened(ManagedRecordingWriter)
    case failed(AudioCaptureError)
    case cancelled
}

struct RecordingFreezeRecoveryReservation: Sendable, Hashable {
    fileprivate let id: UUID
}

/// Bounds PCM snapshots whose final callback outlived the foreground freeze
/// deadline. A stuck callback may retain one old generation while N+1 remains
/// available; N+2 fails start instead of accumulating unlimited 20 MB leases
/// and background waiters.
final class RecordingFreezeRecoveryContainment: @unchecked Sendable {
    static let shared = RecordingFreezeRecoveryContainment()

    private let lock = NSLock()
    private let maximumOutstanding: Int
    private var reservations: Set<RecordingFreezeRecoveryReservation> = []

    init(maximumOutstanding: Int = 2) {
        precondition(maximumOutstanding >= 1)
        self.maximumOutstanding = maximumOutstanding
    }

    func reserve() -> RecordingFreezeRecoveryReservation? {
        lock.withLock {
            guard reservations.count < maximumOutstanding else { return nil }
            let reservation = RecordingFreezeRecoveryReservation(id: UUID())
            reservations.insert(reservation)
            return reservation
        }
    }

    func release(_ reservation: RecordingFreezeRecoveryReservation) {
        lock.withLock {
            precondition(reservations.remove(reservation) != nil)
        }
    }
}

/// Exact-once ownership for one live/cancelled-freeze PCM generation.
final class RecordingFreezeRecoveryLease: @unchecked Sendable {
    private let lock = NSLock()
    private let containment: RecordingFreezeRecoveryContainment
    private var reservation: RecordingFreezeRecoveryReservation?
    let pending: DispatchGroup

    init(
        reservation: RecordingFreezeRecoveryReservation,
        containment: RecordingFreezeRecoveryContainment = .shared,
        pending: DispatchGroup = DispatchGroup()
    ) {
        self.reservation = reservation
        self.containment = containment
        self.pending = pending
        pending.enter()
    }

    func release() {
        let claimed: RecordingFreezeRecoveryReservation? = lock.withLock {
            defer { reservation = nil }
            return reservation
        }
        if let claimed {
            containment.release(claimed)
            pending.leave()
        }
    }
}

/// At most one synchronous `WAVWriter.open()` may be in the kernel at once.
/// Capture never awaits it: a permanently wedged volume consumes one bounded
/// worker while this and every later short take continue through in-memory PCM.
/// A late result is fenced to its exact session and never adopted by N+1.
final class RecordingWriterOpenCoordinator: @unchecked Sendable {
    typealias Open = @Sendable (WAVWriter) throws -> Void
    typealias Dispose = @Sendable (WAVWriter) -> Void
    typealias Completion = @Sendable (RecordingWriterOpenResult) -> Void

    private struct Operation: Sendable {
        let id: UUID
        let session: DictationSessionID
        let disposition: RecordingDisposition?
        let writer: WAVWriter
        var completion: Completion?
        var isOpening = false
        var isCancelled = false
    }

    static let shared = RecordingWriterOpenCoordinator()

    private let lock = NSLock()
    private let open: Open
    private let dispose: Dispose
    private var active: Operation?

    init(
        open: @escaping Open = { try $0.open() },
        dispose: @escaping Dispose = {
            RecordingFileDisposer.shared.submit($0.fileURL)
        }
    ) {
        self.open = open
        self.dispose = dispose
    }

    /// Returns false immediately when an older kernel open is still in flight.
    /// No task or descriptor is created for a rejected request. An accepted one
    /// waits for its slot without a descriptor, until its take gives it up.
    @discardableResult
    func begin(
        writer: WAVWriter,
        session: DictationSessionID,
        disposition: RecordingDisposition? = nil,
        completion: @escaping Completion
    ) -> Bool {
        let operation = Operation(
            id: UUID(),
            session: session,
            disposition: disposition,
            writer: writer,
            completion: completion
        )
        let accepted = lock.withLock {
            guard active == nil else { return false }
            active = operation
            return true
        }
        guard accepted else {
            dispose(writer)
            return false
        }

        let open = open
        Task.detached(priority: .userInitiated) { [self] in
            guard let reservation = await RecordingWriterCloseContainment.shared.reserveInTurn(
                while: { isWanted(operation.id) }
            ) else {
                return finish(
                    operationID: operation.id,
                    result: .failure(.writeFailed("recording writer cleanup is still in progress"))
                )
            }
            // Cancellation can give the place to another take until this point.
            // From here on even a cancelled open occupies it until the syscall returns.
            let mayOpen = lock.withLock {
                guard active?.id == operation.id else { return false }
                active?.isOpening = true
                return true
            }
            guard mayOpen else {
                RecordingWriterCloseContainment.shared.release(reservation)
                return
            }
            let managedWriter = ManagedRecordingWriter(
                writer: writer,
                reservation: reservation
            )
            let result: Result<ManagedRecordingWriter, AudioCaptureError>
            do {
                try open(writer)
                // The actor may be stuck in AVAudioEngine.prepare/start while
                // Escape changes the disposition. Recheck immediately after
                // the non-cancellable open creates the path so deletion never
                // depends on entering that actor again.
                if disposition?.state == .deleteRequested {
                    managedWriter.scheduleAbandon()
                    result = .failure(.writeFailed("recording was cancelled"))
                } else {
                    result = .success(managedWriter)
                }
            } catch {
                managedWriter.scheduleAbandon()
                result = .failure(.writeFailed(String(describing: error)))
            }
            finish(operationID: operation.id, result: result)
        }
        return true
    }

    /// Whether its take still waits for the file.
    private func isWanted(_ operationID: UUID) -> Bool {
        lock.withLock {
            guard let active, active.id == operationID else { return false }
            return !active.isCancelled && active.disposition?.state != .deleteRequested
        }
    }

    func cancel(session: DictationSessionID) {
        var unopened: WAVWriter?
        let completion: Completion? = lock.withLock {
            guard var operation = active,
                  operation.session == session,
                  !operation.isCancelled else { return nil }
            if !operation.isOpening {
                active = nil
                unopened = operation.writer
                return operation.completion
            }
            operation.isCancelled = true
            let completion = operation.completion
            operation.completion = nil
            active = operation
            return completion
        }
        if let unopened { dispose(unopened) }
        completion?(.cancelled)
    }

    private func finish(
        operationID: UUID,
        result: Result<ManagedRecordingWriter, AudioCaptureError>
    ) {
        let finished: Operation? = lock.withLock {
            guard active?.id == operationID else { return nil }
            defer { active = nil }
            return active
        }
        guard let finished else { return }

        if finished.isCancelled || finished.disposition?.state == .deleteRequested {
            dispose(finished.writer)
            if case let .success(managedWriter) = result { managedWriter.scheduleAbandon() }
            if !finished.isCancelled { finished.completion?(.cancelled) }
            return
        }
        switch result {
        case let .success(managedWriter):
            finished.completion?(.opened(managedWriter))
        case let .failure(error):
            dispose(finished.writer)
            if finished.disposition?.state == .deleteRequested {
                finished.completion?(.cancelled)
            } else {
                finished.completion?(.failed(error))
            }
        }
    }
}

/// The audio callback cannot enter an actor. This small lock-protected ledger
/// freezes every callback that began before the tap was removed, including the
/// last word, without putting disk I/O on the real-time audio thread.
final class RecordingPCMBuffer: @unchecked Sendable {
    private enum FreezeOutcome {
        case snapshot(RecordingPCMStorageSnapshot)
        case cancelled
    }

    struct AppendResult {
        /// The frame belonged to a generation already sealed/discarded by a
        /// bounded recovery deadline. Its samples must not reach disk, meter,
        /// first-frame state, or any other old-session side channel.
        let wasRejected: Bool
        let isFirstFrame: Bool
        let didOverflowMemory: Bool
        let didReachHardLimit: Bool
        /// Exact current-frame prefix committed to PCM. At the hard cap this
        /// may be shorter than the converter output and is also what the disk
        /// sink must receive to keep both artifacts byte-order equivalent.
        let committedSamples: [Float]?
    }

    private let lock = NSLock()
    private let maximumSamples: Int
    private let onFlatten: (@Sendable () -> Void)?
    private let onChunkRelease: (@Sendable () -> Void)?
    private let discardReleaseContainment: RecordingPCMDiscardReleaseContainment
    private var chunkHead: RecordingPCMChunk?
    private var deferredReleaseHead: RecordingPCMChunk?
    private var retainedSampleCount = 0
    private var memoryAvailable = true
    private var totalSamples = 0
    private var firstFrameAt: ContinuousClock.Instant?
    private var firstFrameSequence: UInt64?
    private var nextIngressSequence: UInt64 = 0
    private var inputGeneration: UInt64 = 0
    private var acceptingFrames = true
    private var discarded = false
    private var freezeWasCancelled = false
    private var callbacksInFlight = 0
    private var freezeWaiter: CheckedContinuation<FreezeOutcome, Never>?
    private var callbackDrainWaiter: CheckedContinuation<Void, Never>?
    private var deferRecoverySnapshot = false
    private var cancelledRecoveryWaiter:
        CheckedContinuation<RecordingPCMStorageSnapshot, Never>?
    private var cancelledRecoverySnapshot: RecordingPCMStorageSnapshot?
    private var cancelledRecoveryDidProduceSnapshot = false
    private var cancelledRecoveryWasSealed = false

    init(
        maximumSamples: Int,
        onFlatten: (@Sendable () -> Void)? = nil,
        onChunkRelease: (@Sendable () -> Void)? = nil,
        discardReleaseContainment: RecordingPCMDiscardReleaseContainment = .shared
    ) {
        precondition(maximumSamples >= 0)
        self.maximumSamples = maximumSamples
        self.onFlatten = onFlatten
        self.onChunkRelease = onChunkRelease
        self.discardReleaseContainment = discardReleaseContainment
    }

    /// A shared feed can still hold its old handler when the replacement starts.
    /// Keep frames that already have a turn, but issue new ones only to this input.
    func installInput() -> UInt64 {
        lock.withLock {
            inputGeneration += 1
            return inputGeneration
        }
    }

    func beginFrame(sampleTime: AVAudioFramePosition? = nil, input: UInt64 = 0) -> RecordingPCMFrame? {
        lock.lock()
        defer { lock.unlock() }
        guard acceptingFrames, !discarded, input == inputGeneration else { return nil }
        precondition(nextIngressSequence < UInt64.max, "one recording exhausted its frame sequence")
        let frame = RecordingPCMFrame(
            ingressSequence: nextIngressSequence,
            sampleTime: sampleTime
        )
        nextIngressSequence += 1
        callbacksInFlight += 1
        return frame
    }

    /// Closes the real-time admission gate without waiting for callbacks that
    /// already own a frame. Freeze/abort call this before touching AVFAudio so
    /// a blocking `stop()` can never admit more work behind the barrier.
    func closeAdmission() {
        lock.lock()
        acceptingFrames = false
        lock.unlock()
    }

    /// Appends a live three-mic joiner tail flushed during technical recovery
    /// after hardware admission closed, before the recovery snapshot is taken.
    func appendRecoveredTail(
        _ samples: [Float],
        at instant: ContinuousClock.Instant,
        preserveAtLimit: Bool = false
    ) -> AppendResult {
        lock.lock()
        defer { lock.unlock() }
        guard !discarded, !samples.isEmpty else {
            return AppendResult(
                wasRejected: true,
                isFirstFrame: false,
                didOverflowMemory: false,
                didReachHardLimit: false,
                committedSamples: nil
            )
        }
        precondition(nextIngressSequence < UInt64.max, "one recording exhausted its frame sequence")
        let frame = RecordingPCMFrame(
            ingressSequence: nextIngressSequence,
            sampleTime: nil
        )
        nextIngressSequence += 1

        if let existing = cancelledRecoverySnapshot {
            let existingMemoryAvailable = existing.head != nil || existing.totalSamples == 0
            let remaining = maximumSamples - existing.retainedSampleCount
            if preserveAtLimit, existingMemoryAvailable, samples.count > remaining {
                let committed = remaining > 0 ? Array(samples.prefix(remaining)) : []
                let wasFirst = existing.totalSamples == 0 && !committed.isEmpty
                let newHead = committed.isEmpty
                    ? existing.head
                    : RecordingPCMChunk(
                        frame: frame,
                        samples: committed,
                        next: existing.head,
                        onRelease: onChunkRelease
                    )
                cancelledRecoverySnapshot = RecordingPCMStorageSnapshot(
                    head: newHead,
                    deferredReleaseHead: existing.deferredReleaseHead,
                    retainedSampleCount: existing.retainedSampleCount + committed.count,
                    totalSamples: existing.totalSamples + committed.count,
                    firstFrameAt: existing.firstFrameAt ?? (wasFirst ? instant : nil),
                    onFlatten: existing.onFlatten
                )
                return AppendResult(
                    wasRejected: false,
                    isFirstFrame: wasFirst,
                    didOverflowMemory: false,
                    didReachHardLimit: true,
                    committedSamples: committed.isEmpty ? nil : committed
                )
            }
            let wasFirst = existing.totalSamples == 0
            let (newTotal, totalOverflowed) = existing.totalSamples.addingReportingOverflow(samples.count)
            let resolvedTotal = totalOverflowed ? Int.max : newTotal
            var didOverflowMemory = false
            let newHead: RecordingPCMChunk?
            let newDeferred: RecordingPCMChunk?
            let newRetained: Int
            if existingMemoryAvailable {
                if samples.count <= remaining {
                    newHead = RecordingPCMChunk(
                        frame: frame,
                        samples: samples,
                        next: existing.head,
                        onRelease: onChunkRelease
                    )
                    newDeferred = existing.deferredReleaseHead
                    newRetained = existing.retainedSampleCount + samples.count
                } else {
                    newHead = nil
                    newDeferred = existing.head ?? existing.deferredReleaseHead
                    newRetained = 0
                    didOverflowMemory = true
                }
            } else {
                newHead = nil
                newDeferred = existing.deferredReleaseHead
                newRetained = 0
            }
            cancelledRecoverySnapshot = RecordingPCMStorageSnapshot(
                head: newHead,
                deferredReleaseHead: newDeferred,
                retainedSampleCount: newRetained,
                totalSamples: resolvedTotal,
                firstFrameAt: existing.firstFrameAt ?? (wasFirst ? instant : nil),
                onFlatten: existing.onFlatten
            )
            return AppendResult(
                wasRejected: false,
                isFirstFrame: wasFirst,
                didOverflowMemory: didOverflowMemory,
                didReachHardLimit: false,
                committedSamples: samples
            )
        }

        guard !cancelledRecoveryDidProduceSnapshot else {
            return AppendResult(
                wasRejected: true,
                isFirstFrame: false,
                didOverflowMemory: false,
                didReachHardLimit: false,
                committedSamples: nil
            )
        }

        let remaining = maximumSamples - retainedSampleCount
        if preserveAtLimit, memoryAvailable, samples.count > remaining {
            let committed = remaining > 0 ? Array(samples.prefix(remaining)) : []
            let wasFirst = totalSamples == 0 && !committed.isEmpty
            if wasFirst {
                firstFrameSequence = frame.ingressSequence
                firstFrameAt = instant
            }
            if !committed.isEmpty {
                chunkHead = RecordingPCMChunk(
                    frame: frame,
                    samples: committed,
                    next: chunkHead,
                    onRelease: onChunkRelease
                )
                retainedSampleCount += committed.count
                totalSamples += committed.count
            }
            acceptingFrames = false
            return AppendResult(
                wasRejected: false,
                isFirstFrame: wasFirst,
                didOverflowMemory: false,
                didReachHardLimit: true,
                committedSamples: committed.isEmpty ? nil : committed
            )
        }

        let wasFirst = totalSamples == 0
        if firstFrameSequence.map({ frame.ingressSequence < $0 }) ?? true {
            firstFrameSequence = frame.ingressSequence
            firstFrameAt = instant
        }
        let (newTotal, totalOverflowed) = totalSamples.addingReportingOverflow(samples.count)
        totalSamples = totalOverflowed ? Int.max : newTotal
        var didOverflowMemory = false
        if memoryAvailable {
            if samples.count <= remaining {
                chunkHead = RecordingPCMChunk(
                    frame: frame,
                    samples: samples,
                    next: chunkHead,
                    onRelease: onChunkRelease
                )
                retainedSampleCount += samples.count
            } else {
                deferredReleaseHead = chunkHead
                chunkHead = nil
                retainedSampleCount = 0
                memoryAvailable = false
                didOverflowMemory = true
            }
        }
        return AppendResult(
            wasRejected: false,
            isFirstFrame: wasFirst,
            didOverflowMemory: didOverflowMemory,
            didReachHardLimit: false,
            committedSamples: samples
        )
    }

    func append(
        _ samples: [Float],
        frame: RecordingPCMFrame,
        at instant: ContinuousClock.Instant,
        preserveAtLimit: Bool = false
    ) -> AppendResult {
        lock.lock()
        defer { lock.unlock() }
        guard !discarded, !cancelledRecoveryWasSealed, !samples.isEmpty else {
            return AppendResult(
                wasRejected: true,
                isFirstFrame: false,
                didOverflowMemory: false,
                didReachHardLimit: false,
                committedSamples: nil
            )
        }

        let remaining = maximumSamples - retainedSampleCount
        if preserveAtLimit, memoryAvailable, samples.count > remaining {
            // A live disk pipeline is not complete until stop drains and seals
            // it. Keep exactly the prefix that fills the bounded PCM cap and
            // stop admission. Copying at most one current tap frame is bounded;
            // no historical audio is reallocated on the real-time callback.
            let committed = remaining > 0
                ? Array(samples.prefix(remaining))
                : []
            let wasFirst = totalSamples == 0 && !committed.isEmpty
            if wasFirst {
                firstFrameSequence = frame.ingressSequence
                firstFrameAt = instant
            }
            if !committed.isEmpty {
                chunkHead = RecordingPCMChunk(
                    frame: frame,
                    samples: committed,
                    next: chunkHead,
                    onRelease: onChunkRelease
                )
                retainedSampleCount += committed.count
                totalSamples += committed.count
            }
            acceptingFrames = false
            return AppendResult(
                wasRejected: false,
                isFirstFrame: wasFirst,
                didOverflowMemory: false,
                didReachHardLimit: true,
                committedSamples: committed.isEmpty ? nil : committed
            )
        }

        let wasFirst = totalSamples == 0
        if firstFrameSequence.map({ frame.ingressSequence < $0 }) ?? true {
            firstFrameSequence = frame.ingressSequence
            firstFrameAt = instant
        }
        let (newTotal, totalOverflowed) = totalSamples.addingReportingOverflow(samples.count)
        totalSamples = totalOverflowed ? Int.max : newTotal

        var didOverflowMemory = false
        if memoryAvailable {
            if samples.count <= remaining {
                chunkHead = RecordingPCMChunk(
                    frame: frame,
                    samples: samples,
                    next: chunkHead,
                    onRelease: onChunkRelease
                )
                retainedSampleCount += samples.count
            } else {
                // The disk pipeline owns the complete long take. Drop every
                // retained chunk at once rather than keeping an unusable prefix.
                // Keep the chain alive until freeze so ARC cannot recursively
                // destroy historical audio on this real-time callback.
                deferredReleaseHead = chunkHead
                chunkHead = nil
                retainedSampleCount = 0
                memoryAvailable = false
                didOverflowMemory = true
            }
        }
        return AppendResult(
            wasRejected: false,
            isFirstFrame: wasFirst,
            didOverflowMemory: didOverflowMemory,
            didReachHardLimit: false,
            committedSamples: samples
        )
    }

    func endFrame() {
        var freezeCompletion: (CheckedContinuation<FreezeOutcome, Never>, FreezeOutcome)?
        var drainCompletion: CheckedContinuation<Void, Never>?
        var recoveryCompletion: (
            CheckedContinuation<RecordingPCMStorageSnapshot, Never>,
            RecordingPCMStorageSnapshot
        )?
        lock.lock()
        callbacksInFlight -= 1
        precondition(callbacksInFlight >= 0)
        if callbacksInFlight == 0, let waiter = freezeWaiter {
            freezeWaiter = nil
            freezeCompletion = (waiter, .snapshot(takeSnapshotLocked()))
        } else if callbacksInFlight == 0, let drainWaiter = callbackDrainWaiter {
            callbackDrainWaiter = nil
            drainCompletion = drainWaiter
        } else if callbacksInFlight == 0,
                  freezeWasCancelled,
                  !deferRecoverySnapshot,
                  !cancelledRecoveryDidProduceSnapshot {
            let snapshot = takeSnapshotLocked()
            cancelledRecoveryDidProduceSnapshot = true
            if let waiter = cancelledRecoveryWaiter {
                cancelledRecoveryWaiter = nil
                recoveryCompletion = (waiter, snapshot)
            } else {
                cancelledRecoverySnapshot = snapshot
            }
        }
        lock.unlock()
        if let (waiter, outcome) = freezeCompletion {
            waiter.resume(returning: outcome)
        }
        drainCompletion?.resume()
        if let (waiter, snapshot) = recoveryCompletion {
            waiter.resume(returning: snapshot)
        }
    }

    func freeze(
        retainSamples: @Sendable () -> Bool = { true }
    ) async -> FrozenPCM {
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation {
                (continuation: CheckedContinuation<FreezeOutcome, Never>) in
                lock.lock()
                acceptingFrames = false
                if freezeWasCancelled {
                    lock.unlock()
                    continuation.resume(returning: .cancelled)
                } else if callbacksInFlight == 0 {
                    let snapshot = takeSnapshotLocked()
                    lock.unlock()
                    continuation.resume(returning: .snapshot(snapshot))
                } else {
                    precondition(freezeWaiter == nil, "PCM can only be frozen once")
                    freezeWaiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            self.cancelFreezeWait()
        }

        switch outcome {
        case .cancelled:
            return FrozenPCM(
                samples: nil,
                totalSamples: 0,
                firstFrameAt: nil,
                recoverySnapshotPending: true
            )
        case let .snapshot(snapshot):
            if Task.isCancelled {
                storeCancelledRecoverySnapshot(snapshot)
                return FrozenPCM(
                    samples: nil,
                    totalSamples: snapshot.totalSamples,
                    firstFrameAt: snapshot.firstFrameAt,
                    recoverySnapshotPending: true
                )
            }
            guard retainSamples() else {
                return FrozenPCM(
                    samples: nil,
                    totalSamples: snapshot.totalSamples,
                    firstFrameAt: snapshot.firstFrameAt
                )
            }
            return snapshot.flatten()
        }
    }

    /// Waits up to `callbackGrace` for already-admitted hardware callbacks to
    /// finish, then fences late callbacks without taking the recovery snapshot
    /// yet so recovery can flush any pending live three-mic tail into PCM first.
    func waitForCallbacksOrGrace(callbackGrace: Duration = .milliseconds(50)) async {
        let shouldWait: Bool = lock.withLock {
            acceptingFrames = false
            freezeWasCancelled = true
            deferRecoverySnapshot = true
            if discarded || callbacksInFlight == 0 || cancelledRecoveryDidProduceSnapshot {
                cancelledRecoveryWasSealed = true
                return false
            }
            return true
        }
        guard shouldWait else { return }
        let watchdog = Task.detached(priority: .utility) { [self] in
            do {
                try await Task.sleep(for: callbackGrace)
            } catch {
                return
            }
            sealLateCallbacksForRecovery()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if discarded || callbacksInFlight == 0 || cancelledRecoveryWasSealed || cancelledRecoveryDidProduceSnapshot {
                cancelledRecoveryWasSealed = true
                lock.unlock()
                continuation.resume()
            } else {
                precondition(callbackDrainWaiter == nil, "callback recovery drain can only be awaited once")
                callbackDrainWaiter = continuation
                lock.unlock()
            }
        }
        watchdog.cancel()
    }

    private func sealLateCallbacksForRecovery() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            acceptingFrames = false
            freezeWasCancelled = true
            cancelledRecoveryWasSealed = true
            let waiting = callbackDrainWaiter
            callbackDrainWaiter = nil
            return waiting
        }
        waiter?.resume()
    }

    /// Completes only for a foreground freeze that was cancelled. Historical
    /// chunks and any callback already admitted before stop remain owned here;
    /// flattening happens on the bounded recovery task, never the audio thread.
    func recoverAfterCancelledFreeze(
        prefrozen: FrozenPCM? = nil,
        callbackGrace: Duration = .milliseconds(50),
        retainSamples: @Sendable () -> Bool = { true }
    ) async -> FrozenPCM {
        if let prefrozen, !prefrozen.recoverySnapshotPending {
            lock.withLock { deferRecoverySnapshot = false }
            guard retainSamples() else {
                return FrozenPCM(
                    samples: nil,
                    totalSamples: prefrozen.totalSamples,
                    firstFrameAt: prefrozen.firstFrameAt
                )
            }
            return prefrozen
        }

        let alreadySealed: Bool = lock.withLock {
            acceptingFrames = false
            freezeWasCancelled = true
            deferRecoverySnapshot = false
            return cancelledRecoveryWasSealed
        }

        if alreadySealed {
            sealCancelledRecoveryPrefix()
        }

        // AVFAudio normally finishes an admitted converter callback within a
        // few milliseconds. Give it a short chance to preserve the final
        // frame, then atomically seal the already committed prefix. A callback
        // wedged forever can therefore retain at most one bounded lease; its
        // eventual append is fenced and cannot mutate the recovered artifact.
        let watchdog: Task<Void, Never>? = alreadySealed ? nil : Task.detached(priority: .utility) { [self] in
            do {
                try await Task.sleep(for: callbackGrace)
            } catch {
                return
            }
            sealCancelledRecoveryPrefix()
        }
        let snapshot = await awaitCancelledRecoverySnapshot()
        watchdog?.cancel()
        guard retainSamples() else {
            return FrozenPCM(
                samples: nil,
                totalSamples: snapshot.totalSamples,
                firstFrameAt: snapshot.firstFrameAt
            )
        }
        return snapshot.flatten()
    }

    private func awaitCancelledRecoverySnapshot() async -> RecordingPCMStorageSnapshot {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let ready = cancelledRecoverySnapshot {
                cancelledRecoverySnapshot = nil
                lock.unlock()
                continuation.resume(returning: ready)
            } else if !cancelledRecoveryDidProduceSnapshot,
                      (discarded || callbacksInFlight == 0) {
                let ready = takeSnapshotLocked()
                cancelledRecoveryDidProduceSnapshot = true
                lock.unlock()
                continuation.resume(returning: ready)
            } else {
                precondition(
                    cancelledRecoveryWaiter == nil
                        && !cancelledRecoveryDidProduceSnapshot,
                    "cancelled PCM recovery can only be claimed once"
                )
                cancelledRecoveryWaiter = continuation
                lock.unlock()
            }
        }
    }

    private func sealCancelledRecoveryPrefix() {
        var recoveryCompletion: (
            CheckedContinuation<RecordingPCMStorageSnapshot, Never>,
            RecordingPCMStorageSnapshot
        )?
        lock.lock()
        acceptingFrames = false
        freezeWasCancelled = true
        cancelledRecoveryWasSealed = true
        if !cancelledRecoveryDidProduceSnapshot {
            let snapshot = takeSnapshotLocked()
            cancelledRecoveryDidProduceSnapshot = true
            if let waiter = cancelledRecoveryWaiter {
                cancelledRecoveryWaiter = nil
                recoveryCompletion = (waiter, snapshot)
            } else {
                cancelledRecoverySnapshot = snapshot
            }
        }
        lock.unlock()
        if let (waiter, snapshot) = recoveryCompletion {
            waiter.resume(returning: snapshot)
        }
    }

    func discard() {
        var freezeCompletion: CheckedContinuation<FreezeOutcome, Never>?
        var drainCompletion: CheckedContinuation<Void, Never>?
        var recoveryCompletion: (
            CheckedContinuation<RecordingPCMStorageSnapshot, Never>,
            RecordingPCMStorageSnapshot
        )?
        lock.lock()
        acceptingFrames = false
        discarded = true
        freezeWasCancelled = true
        deferRecoverySnapshot = false
        cancelledRecoveryWasSealed = true
        let discardedStorage = RecordingPCMDiscardedStorage(
            chunkHead: chunkHead,
            deferredReleaseHead: deferredReleaseHead,
            recoverySnapshot: cancelledRecoverySnapshot
        )
        chunkHead = nil
        deferredReleaseHead = nil
        cancelledRecoverySnapshot = nil
        retainedSampleCount = 0
        memoryAvailable = false
        if let waiter = freezeWaiter {
            freezeWaiter = nil
            freezeCompletion = waiter
        }
        if let drainWaiter = callbackDrainWaiter {
            callbackDrainWaiter = nil
            drainCompletion = drainWaiter
        }
        let emptySnapshot = makeEmptySnapshotLocked()
        if let waiter = cancelledRecoveryWaiter {
            cancelledRecoveryWaiter = nil
            cancelledRecoveryDidProduceSnapshot = true
            recoveryCompletion = (waiter, emptySnapshot)
        } else if !cancelledRecoveryDidProduceSnapshot
                    || discardedStorage.recoverySnapshot != nil {
            // A foreground freeze may schedule its recovery just after this
            // destructive abort returns. Give that claimant an explicit empty
            // terminal snapshot rather than waiting for the stuck callback.
            cancelledRecoveryDidProduceSnapshot = true
            cancelledRecoverySnapshot = emptySnapshot
        }
        lock.unlock()
        discardReleaseContainment.submit(discardedStorage)
        freezeCompletion?.resume(returning: .cancelled)
        drainCompletion?.resume()
        if let (waiter, snapshot) = recoveryCompletion {
            waiter.resume(returning: snapshot)
        }
    }

    private func cancelFreezeWait() {
        var freezeCompletion: CheckedContinuation<FreezeOutcome, Never>?
        lock.lock()
        acceptingFrames = false
        freezeWasCancelled = true
        if let waiter = freezeWaiter {
            freezeWaiter = nil
            freezeCompletion = waiter
        }
        lock.unlock()
        freezeCompletion?.resume(returning: .cancelled)
    }

    private func storeCancelledRecoverySnapshot(_ snapshot: RecordingPCMStorageSnapshot) {
        lock.lock()
        precondition(
            cancelledRecoverySnapshot == nil
                && !cancelledRecoveryDidProduceSnapshot
        )
        cancelledRecoverySnapshot = snapshot
        cancelledRecoveryDidProduceSnapshot = true
        freezeWasCancelled = true
        lock.unlock()
    }

    private func takeSnapshotLocked() -> RecordingPCMStorageSnapshot {
        let snapshot = RecordingPCMStorageSnapshot(
            head: memoryAvailable ? chunkHead : nil,
            deferredReleaseHead: deferredReleaseHead,
            retainedSampleCount: memoryAvailable ? retainedSampleCount : 0,
            totalSamples: totalSamples,
            firstFrameAt: firstFrameAt,
            onFlatten: onFlatten
        )
        chunkHead = nil
        deferredReleaseHead = nil
        retainedSampleCount = 0
        memoryAvailable = false
        return snapshot
    }

    private func makeEmptySnapshotLocked() -> RecordingPCMStorageSnapshot {
        RecordingPCMStorageSnapshot(
            head: nil,
            deferredReleaseHead: nil,
            retainedSampleCount: 0,
            totalSamples: totalSamples,
            firstFrameAt: firstFrameAt,
            onFlatten: onFlatten
        )
    }
}

/// Disk health is independent from recognizer-ready PCM. A full or stalled
/// disk is fatal only after the bounded memory copy is unavailable too.
final class RecordingDiskState: @unchecked Sendable {
    private let lock = NSLock()
    private let writer: WAVWriter
    private let onUnrecoverableFailure: @Sendable (AudioCaptureError) -> Void
    private var failure: AudioCaptureError?
    private var memoryAvailable = true
    private var didNotify = false

    init(
        writer: WAVWriter,
        onUnrecoverableFailure: @escaping @Sendable (AudioCaptureError) -> Void
    ) {
        self.writer = writer
        self.onUnrecoverableFailure = onUnrecoverableFailure
    }

    func append(_ samples: [Float]) async {
        let canWrite = lock.withLock { failure == nil }
        guard canWrite else { return }

        guard await RecordingGate.writing.enter() else {
            markFailed(.writeFailed("another audio disk write is still in progress"))
            return
        }
        defer { RecordingGate.writing.leave() }

        do {
            try writer.append(samples)
        } catch {
            markFailed(.writeFailed(String(describing: error)))
        }
    }

    func queueOverflowed() {
        markFailed(.writeFailed("the audio disk queue couldn't keep up"))
    }

    func memoryDidOverflow() {
        var notification: AudioCaptureError?
        lock.lock()
        memoryAvailable = false
        if let failure, !didNotify {
            didNotify = true
            notification = failure
        }
        lock.unlock()
        if let notification { onUnrecoverableFailure(notification) }
    }

    var recordedFailure: AudioCaptureError? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }

    private func markFailed(_ error: AudioCaptureError) {
        var notification: AudioCaptureError?
        lock.lock()
        if failure == nil { failure = error }
        if !memoryAvailable, !didNotify {
            didNotify = true
            notification = failure
        }
        lock.unlock()
        if let notification { onUnrecoverableFailure(notification) }
    }
}

final class RecordingDiskPipeline: @unchecked Sendable {
    let writer: WAVWriter
    let managedWriter: ManagedRecordingWriter?
    let disk: RecordingDiskState
    let sink: FrameSink
    let enqueue: @Sendable ([Float]) -> Void

    init(
        writer: WAVWriter,
        disk: RecordingDiskState,
        sink: FrameSink,
        enqueue: @escaping @Sendable ([Float]) -> Void
    ) {
        self.writer = writer
        managedWriter = nil
        self.disk = disk
        self.sink = sink
        self.enqueue = enqueue
    }

    init(
        managedWriter: ManagedRecordingWriter,
        disk: RecordingDiskState,
        sink: FrameSink,
        enqueue: @escaping @Sendable ([Float]) -> Void
    ) {
        writer = managedWriter.writer
        self.managedWriter = managedWriter
        self.disk = disk
        self.sink = sink
        self.enqueue = enqueue
    }
}

/// Keep a bounded opening backlog so a short `WAVWriter.open()` delay does
/// not turn an otherwise healthy recording into a memory-only take. A writer
/// that outlives this backlog cannot attach with a missing prefix.
final class RecordingDiskAttachment: @unchecked Sendable {
    private enum State {
        case opening
        case attached(RecordingDiskPipeline)
        case unavailable
    }

    private let lock = NSLock()
    private let cancelOpen: @Sendable () -> Void
    private var state: State = .opening
    private var openingFrames: [[Float]] = []

    init(cancelOpen: @escaping @Sendable () -> Void) {
        self.cancelOpen = cancelOpen
    }

    /// Replay the opening prefix before a newer frame can reach this writer.
    /// Enqueueing is bounded and performs no disk I/O while holding the lock.
    func attach(_ pipeline: RecordingDiskPipeline) -> Bool {
        lock.withLock {
            guard case .opening = state else { return false }
            state = .attached(pipeline)
            for samples in openingFrames { pipeline.enqueue(samples) }
            openingFrames.removeAll()
            return true
        }
    }

    func openFailed() {
        lock.withLock {
            guard case .opening = state else { return }
            state = .unavailable
            openingFrames.removeAll()
        }
    }

    /// Commit one converted frame to the bounded PCM fast path and its disk
    /// copy in the same order. Only a missing/failed disk needs a capacity stop;
    /// a healthy disk lets the recording outlive the in-memory fast path.
    func append(
        _ samples: [Float],
        frame: RecordingPCMFrame,
        at instant: ContinuousClock.Instant,
        to pcm: RecordingPCMBuffer
    ) -> RecordingPCMBuffer.AppendResult {
        let canContinueOnDisk = lock.withLock {
            guard case let .attached(pipeline) = state else { return false }
            return pipeline.disk.recordedFailure == nil
        }
        let result = pcm.append(
            samples, frame: frame, at: instant, preserveAtLimit: !canContinueOnDisk
        )
        // A queued write can fail after the health snapshot above. Transfer
        // failure reporting before enqueueing this frame: a late error stops
        // capture visibly and leaves the raw WAV for launch-time recovery.
        if result.didOverflowMemory { _ = memoryDidOverflow() }
        if let committed = result.committedSamples { submit(committed) }
        return result
    }

    /// Called inside the sequenced lossless commit. Opening frames share their
    /// sample storage with PCM; their count never exceeds the disk queue bound.
    func submit(_ samples: [Float]) {
        var enqueue: (@Sendable ([Float]) -> Void)?
        var shouldCancelOpen = false
        lock.withLock {
            switch state {
            case .opening:
                if openingFrames.count < FrameSink.defaultCapacity {
                    openingFrames.append(samples)
                } else {
                    state = .unavailable
                    openingFrames.removeAll()
                    shouldCancelOpen = true
                }
            case let .attached(pipeline):
                enqueue = pipeline.enqueue
            case .unavailable:
                break
            }
        }
        if shouldCancelOpen { cancelOpen() }
        enqueue?(samples)
    }

    /// Stops a still-opening writer after the memory-only hard cap. If attach
    /// won the preceding lock race, retain that pipeline: it contains exactly
    /// the same committed prefix because the overflowing frame is not sent.
    func closeForMemoryLimit() {
        var shouldCancelOpen = false
        lock.withLock {
            if case .opening = state {
                state = .unavailable
                openingFrames.removeAll()
                shouldCancelOpen = true
            }
        }
        if shouldCancelOpen { cancelOpen() }
    }

    /// Transfers failure reporting to the disk once PCM no longer covers the
    /// whole take. The file becomes readable only after finalization drains it.
    func memoryDidOverflow() -> Bool {
        let disk: RecordingDiskState? = lock.withLock {
            guard case let .attached(pipeline) = state else { return nil }
            return pipeline.disk
        }
        disk?.memoryDidOverflow()
        return disk != nil
    }

    /// Appends a live three-mic joiner tail flushed during technical recovery
    /// into both PCM and an already-attached disk pipeline before finalization.
    func appendRecoveredTail(
        _ samples: [Float],
        at instant: ContinuousClock.Instant,
        to pcm: RecordingPCMBuffer
    ) -> RecordingPCMBuffer.AppendResult {
        let canContinueOnDisk = lock.withLock {
            guard case let .attached(pipeline) = state else { return false }
            return pipeline.disk.recordedFailure == nil
        }
        let result = pcm.appendRecoveredTail(
            samples,
            at: instant,
            preserveAtLimit: !canContinueOnDisk
        )
        if result.didOverflowMemory { _ = memoryDidOverflow() }
        if let committed = result.committedSamples { submit(committed) }
        if result.didReachHardLimit { closeForMemoryLimit() }
        return result
    }

    /// Cancels a still-opening background writer without tearing down an
    /// already-attached disk pipeline so technical recovery can flush the live
    /// joiner tail into the attached file before sealing it.
    func cancelOpeningIfNeeded() {
        var shouldCancelOpen = false
        lock.withLock {
            if case .opening = state {
                state = .unavailable
                openingFrames.removeAll()
                shouldCancelOpen = true
            }
        }
        if shouldCancelOpen { cancelOpen() }
    }

    /// Closes attachment and transfers a complete pipeline to finalization.
    /// An outstanding open is cancelled but remains contained by the global
    /// one-flight coordinator until its kernel call eventually returns.
    func takePipeline() -> RecordingDiskPipeline? {
        var pipeline: RecordingDiskPipeline?
        var shouldCancelOpen = false
        lock.withLock {
            switch state {
            case .opening:
                shouldCancelOpen = true
            case let .attached(attached):
                pipeline = attached
            case .unavailable:
                break
            }
            state = .unavailable
            openingFrames.removeAll()
        }
        if shouldCancelOpen { cancelOpen() }
        return pipeline
    }
}

struct RecordingEngineStartReservation: Sendable, Hashable {
    fileprivate let id: UUID
}

enum RecordingEngineStartOutcome: Sendable, Equatable {
    case started
    case failed(AudioCaptureError)
    case cancelled
}

/// Executes cancellation-deaf AVFAudio startup outside `MicrophoneCapture`'s
/// reusable actor. Logical cancellation resumes the exact generation waiter
/// immediately, while the native call and its engine remain charged to this
/// process-wide bound until they really return.
///
/// Two slots are deliberate: one permanently executing generation may exist
/// while N+1 gets an independent attempt and controller deadline. A second
/// permanent fault rejects N+2 before another engine or detached task exists.
final class RecordingEngineStartContainment: @unchecked Sendable {
    typealias Operation = @Sendable () -> Result<Void, AudioCaptureError>
    typealias Abandon = @Sendable () -> Void

    private enum Phase {
        case reserved
        case running
    }

    private struct Entry {
        var phase: Phase = .reserved
        var isCancelled = false
        var continuation: CheckedContinuation<RecordingEngineStartOutcome, Never>?
        var onAbandon: Abandon?
    }

    static let shared = RecordingEngineStartContainment()

    private let lock = NSLock()
    private let maximumOutstanding: Int
    private let queue: DispatchQueue
    private var entries: [RecordingEngineStartReservation: Entry] = [:]

    init(maximumOutstanding: Int = 2) {
        precondition(maximumOutstanding >= 1)
        self.maximumOutstanding = maximumOutstanding
        queue = DispatchQueue(
            label: "is.waiwai.dictation.capture-start",
            qos: .userInteractive,
            attributes: .concurrent
        )
    }

    func reserve() -> RecordingEngineStartReservation? {
        lock.withLock {
            guard entries.count < maximumOutstanding else { return nil }
            let reservation = RecordingEngineStartReservation(id: UUID())
            entries[reservation] = Entry()
            return reservation
        }
    }

    /// Releases setup capacity before a native start operation was submitted.
    func release(_ reservation: RecordingEngineStartReservation) {
        lock.withLock {
            guard let entry = entries[reservation] else {
                preconditionFailure("unknown engine start reservation")
            }
            precondition(entry.phase == .reserved && entry.continuation == nil)
            entries[reservation] = nil
        }
    }

    func start(
        reservation: RecordingEngineStartReservation,
        operation: @escaping Operation,
        onAbandon: @escaping Abandon
    ) async -> RecordingEngineStartOutcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                var shouldLaunch = false
                var wasAlreadyCancelled = false

                lock.lock()
                guard var entry = entries[reservation] else {
                    lock.unlock()
                    continuation.resume(returning: .cancelled)
                    return
                }
                precondition(entry.phase == .reserved && entry.continuation == nil)
                if entry.isCancelled {
                    entries[reservation] = nil
                    wasAlreadyCancelled = true
                } else {
                    entry.phase = .running
                    entry.continuation = continuation
                    entry.onAbandon = onAbandon
                    entries[reservation] = entry
                    shouldLaunch = true
                }
                lock.unlock()

                if wasAlreadyCancelled {
                    onAbandon()
                    continuation.resume(returning: .cancelled)
                } else if shouldLaunch {
                    // A cancellation-deaf native call must not occupy a Swift
                    // cooperative executor thread. The admission table above
                    // bounds this blocking GCD lane to two live generations.
                    queue.async { [self] in
                        let outcome: RecordingEngineStartOutcome
                        switch operation() {
                        case .success:
                            outcome = .started
                        case let .failure(error):
                            outcome = .failed(error)
                        }
                        finish(reservation: reservation, outcome: outcome)
                    }
                }
            }
        } onCancel: {
            self.cancel(reservation: reservation)
        }
    }

    /// Whether the take behind this reservation was cancelled. A running
    /// operation asks between its native calls, so a take that ended while
    /// one of them was blocked never makes the next one.
    func isCancelled(_ reservation: RecordingEngineStartReservation) -> Bool {
        lock.withLock { entries[reservation]?.isCancelled ?? true }
    }

    /// Cancels only the logical waiter. A running native call keeps its slot,
    /// engine, and eventual exact-generation cleanup closure until completion.
    func cancel(reservation: RecordingEngineStartReservation) {
        let continuation: CheckedContinuation<RecordingEngineStartOutcome, Never>? =
            lock.withLock {
                guard var entry = entries[reservation], !entry.isCancelled else {
                    return nil
                }
                entry.isCancelled = true
                let continuation = entry.continuation
                entry.continuation = nil
                entries[reservation] = entry
                return continuation
            }
        continuation?.resume(returning: .cancelled)
    }

    private func finish(
        reservation: RecordingEngineStartReservation,
        outcome: RecordingEngineStartOutcome
    ) {
        let completion: (
            CheckedContinuation<RecordingEngineStartOutcome, Never>?,
            Abandon?
        ) = lock.withLock {
            guard let entry = entries.removeValue(forKey: reservation) else {
                return (nil, nil)
            }
            precondition(entry.phase == .running)
            if entry.isCancelled {
                return (nil, entry.onAbandon)
            }
            return (entry.continuation, nil)
        }
        completion.1?()
        completion.0?.resume(returning: outcome)
    }
}

struct RecordingEngineShutdownReservation: Sendable, Hashable {
    fileprivate let id: UUID
}

/// A stop/removeTap call belongs to an abandoned AVFAudio generation. It may
/// block inside the framework, so it runs outside the capture actor. Capacity
/// is globally bounded to one executing shutdown plus one live/pending N+1;
/// a second wedged join fails a later start instead of leaking tasks forever.
final class RecordingEngineShutdownContainment: @unchecked Sendable {
    typealias Operation = @Sendable () -> Void

    private struct Job: Sendable {
        let reservation: RecordingEngineShutdownReservation
        let operation: Operation
    }

    static let shared = RecordingEngineShutdownContainment()

    private let lock = NSLock()
    private var reservations: Set<RecordingEngineShutdownReservation> = []
    private var active: Job?
    private var pending: Job?

    /// Reserve containment before constructing a live generation. With one
    /// old shutdown wedged, exactly N+1 can still start and later wait pending.
    func reserve() -> RecordingEngineShutdownReservation? {
        lock.withLock {
            let occupied = reservations.count + (active == nil ? 0 : 1) + (pending == nil ? 0 : 1)
            guard occupied < 2 else { return nil }
            let reservation = RecordingEngineShutdownReservation(id: UUID())
            reservations.insert(reservation)
            return reservation
        }
    }

    func release(_ reservation: RecordingEngineShutdownReservation) {
        lock.withLock {
            precondition(reservations.remove(reservation) != nil)
        }
    }

    func submit(
        reservation: RecordingEngineShutdownReservation,
        microphone: any CaptureInput
    ) {
        submit(reservation: reservation) { microphone.stop() }
    }

    func submit(
        reservation: RecordingEngineShutdownReservation,
        operation: @escaping Operation
    ) {
        let job = Job(reservation: reservation, operation: operation)
        let shouldLaunch: Bool = lock.withLock {
            precondition(reservations.remove(reservation) != nil)
            if active == nil {
                active = job
                return true
            }
            precondition(pending == nil, "shutdown containment reservation exceeded")
            pending = job
            return false
        }
        if shouldLaunch { launch(job) }
    }

    /// The one thread in this package allowed to block.
    ///
    /// `job.operation()` is the microphone's `stop()` (an I/O proc stop, or
    /// the engine's `stop()` + `removeTap(onBus:)`), and the comment above
    /// this class says what those do: they may block inside Core Audio. This
    /// used to run in `Task.detached`, which puts it on Swift's
    /// cooperative pool — the pool that has one thread per core and that Swift
    /// documents you must never block, because a blocked thread is not yielded,
    /// it is simply gone.
    ///
    /// It ran there on the ordinary stop path, at the end of every dictation.
    /// The recognition that follows is suspended on that same pool, so a
    /// teardown that parked inside the framework held the result behind it —
    /// which is what the field logs show: recognition seconds long around an
    /// inference call that never exceeded 1.07 s, with the main thread awake
    /// the whole time and only the pool asleep.
    ///
    /// A dedicated queue costs one OS thread that spends its life idle. That
    /// is the correct price for a call that is allowed to block.
    static let teardownQueueLabel = "is.waiwai.dictation.audio-teardown"

    private static let teardownQueue = DispatchQueue(
        label: teardownQueueLabel,
        qos: .userInitiated
    )

    private func launch(_ job: Job) {
        Self.teardownQueue.async { [self] in
            job.operation()
            finished(job)
        }
    }

    private func finished(_ job: Job) {
        let next: Job? = lock.withLock {
            guard active?.reservation == job.reservation else { return nil }
            let next = pending
            active = next
            pending = nil
            return next
        }
        if let next { launch(next) }
    }
}

/// The start has one strict owner: the detached start operation. It opens the
/// microphone too, and asks which one, because both are Core Audio calls that
/// can wedge just like starting: run on the capture actor, one wedged open held
/// the containment of its own take and the next key-down behind it.
/// No stop is permitted until `run()` returns and the exact shutdown lease is
/// claimed.
private final class RecordingEngineStartJob: @unchecked Sendable {
    typealias Prepare = @Sendable (any CaptureInput) throws -> Void

    private let reservation: RecordingEngineStartReservation
    private let device: @Sendable () -> AudioDeviceID?
    private let open: CaptureInputOpener
    private let openOrdinary: CaptureInputOpener
    private let mayBegin: @Sendable () -> Bool
    private let lease: RecordingEngineShutdownLease
    private let attachPauseStamp: @Sendable (any CaptureInput) -> Void
    private let prepare: Prepare

    init(
        reservation: RecordingEngineStartReservation,
        device: @escaping @Sendable () -> AudioDeviceID?,
        open: @escaping CaptureInputOpener,
        openOrdinary: @escaping CaptureInputOpener,
        mayBegin: @escaping @Sendable () -> Bool,
        lease: RecordingEngineShutdownLease,
        attachPauseStamp: @escaping @Sendable (any CaptureInput) -> Void = { _ in },
        prepare: @escaping Prepare
    ) {
        self.reservation = reservation
        self.device = device
        self.open = open
        self.openOrdinary = openOrdinary
        self.mayBegin = mayBegin
        self.lease = lease
        self.attachPauseStamp = attachPauseStamp
        self.prepare = prepare
    }

    func run() -> Result<Void, AudioCaptureError> {
        do {
            var microphone = try open(device())
            // From here on, whatever happens, this microphone is closed by
            // the lease and by nobody else.
            lease.adopt(microphone)
            attachPauseStamp(microphone)
            // A device that can hold what it hears starts first and gets its
            // converter after: the person is already speaking, and building
            // the converter is work that can wait for a page on a Mac that
            // has paged the app out.
            if !microphone.handlerMayFollowStart { try prepare(microphone) }
            // A take contained while its microphone was opening is over.
            // Starting now would light the microphone after the person was
            // told "Dictation was stopped". Its abandon closes it unstarted,
            // and the containment ignores this result.
            guard !RecordingEngineStartContainment.shared.isCancelled(reservation), mayBegin() else {
                return .failure(.engineUnavailable("the take ended before the microphone opened"))
            }
            do {
                try microphone.start()
            } catch where microphone is any ThreeMicTaggedCaptureInput && microphone.handlerMayFollowStart {
                // macOS showed the three and didn't let them begin. Nobody loses a take to them.
                microphone.stop()
                microphone = try openOrdinary(device())
                lease.adopt(microphone)
                attachPauseStamp(microphone)
                // It may have been called off meanwhile, and `mayBegin` has had its one answer.
                guard !RecordingEngineStartContainment.shared.isCancelled(reservation) else {
                    return .failure(.engineUnavailable("the take ended before the microphone opened"))
                }
                if !microphone.handlerMayFollowStart { try prepare(microphone) }
                try microphone.start()
            }
            if microphone.handlerMayFollowStart { try prepare(microphone) }
            return .success(())
        } catch let error as AudioCaptureError {
            return .failure(error)
        } catch {
            return .failure(.engineUnavailable(error.localizedDescription))
        }
    }
}

/// Exact-once shutdown ownership shared by the start lane and capture actor.
/// A cancelled start keeps this lease with its native operation; an adopted
/// start transfers the same lease into normal freeze/abort teardown.
///
/// The microphone arrives from inside the start job. A take whose microphone
/// never opened has nothing to stop and gives its shutdown slot straight
/// back; otherwise two failed opens would hold both slots and refuse every
/// later take.
private final class RecordingEngineShutdownLease: @unchecked Sendable {
    private let lock = NSLock()
    private let containment: RecordingEngineShutdownContainment
    private var reservation: RecordingEngineShutdownReservation?
    private var microphone: (any CaptureInput)?
    private var detachingMicrophone: (any CaptureInput)?
    private var sealedInputs: Set<ObjectIdentifier> = []
    private var lastMetadata: TakeMicrophone?

    init(
        reservation: RecordingEngineShutdownReservation,
        containment: RecordingEngineShutdownContainment = .shared
    ) {
        self.reservation = reservation
        self.containment = containment
    }

    /// Called once, by the start job, the moment the microphone is open.
    func adopt(_ microphone: any CaptureInput) {
        lock.withLock {
            self.microphone = microphone
            lastMetadata = TakeMicrophone(kind: microphone.kind, sampleRate: microphone.format.sampleRate)
        }
    }

    var adopted: (any CaptureInput)? {
        lock.withLock { microphone }
    }

    var microphoneMetadata: TakeMicrophone? {
        lock.withLock { lastMetadata }
    }

    var canReopen: Bool { lock.withLock { reservation != nil } }

    /// Detaches the current input before an in-take hot-swap stops it on the
    /// reopen queue, transferring sole `stop()` ownership to the caller while
    /// keeping a reference in `detachingMicrophone` so a concurrent freeze can
    /// still seal and drain its ring before flushing the live joiner.
    func detachForReplacement() -> (any CaptureInput)? {
        lock.withLock {
            guard reservation != nil else { return nil }
            let current = microphone
            microphone = nil
            detachingMicrophone = current
            return current
        }
    }

    /// Clears `detachingMicrophone` once the reopen queue finishes stopping and
    /// draining the previous input.
    func finishDetachingReplacement(_ input: any CaptureInput) {
        lock.withLock {
            if detachingMicrophone === input {
                detachingMicrophone = nil
            }
        }
    }

    /// Seals whichever input (active or currently detaching during replacement)
    /// owns a `CaptureRing`, at most once per input instance, so freeze drains
    /// every accepted cycle before flushing the joiner and closing PCM.
    func sealActiveOrDetachingInput() -> (drain: AsyncStream<Void>?, overflowed: Bool)? {
        let target: (any CaptureInput)? = lock.withLock {
            guard let candidate = microphone ?? detachingMicrophone else { return nil }
            let id = ObjectIdentifier(candidate)
            guard sealedInputs.insert(id).inserted else { return nil }
            return candidate
        }
        guard let target else { return nil }
        if let hal = target as? HALCaptureInput {
            return hal.sealForFreeze()
        }
        if let threeMicInput = target as? any ThreeMicTaggedCaptureInput {
            return threeMicInput.sealForFreeze()
        }
        return nil
    }

    /// Installs the replacement input after a hot-swap. Returns `false` if the
    /// take already ended (reservation scheduled), in which case the caller
    /// must stop `replacement` itself.
    func installReplacement(_ replacement: any CaptureInput) -> Bool {
        lock.withLock {
            guard reservation != nil else { return false }
            microphone = replacement
            lastMetadata = TakeMicrophone(kind: replacement.kind, sampleRate: replacement.format.sampleRate)
            return true
        }
    }

    func schedule() {
        let (claimed, microphone): (RecordingEngineShutdownReservation?, (any CaptureInput)?) =
            lock.withLock {
                defer { reservation = nil }
                return (reservation, self.microphone)
            }
        guard let claimed else { return }
        guard let microphone else {
            containment.release(claimed)
            return
        }
        containment.submit(reservation: claimed, microphone: microphone)
    }
}

/// Controller-issued IDs are process-monotonic. Remembering the greatest
/// cancellation is a bounded tombstone: if abort enters this actor before its
/// matching start, that late (or any older) request can never resurrect audio.
struct RecordingSessionTombstones {
    private var cancelledThrough: DictationSessionID?

    mutating func recordCancellation(_ session: DictationSessionID) {
        if cancelledThrough.map({ $0 < session }) ?? true {
            cancelledThrough = session
        }
    }

    func contains(_ session: DictationSessionID) -> Bool {
        cancelledThrough.map { session <= $0 } ?? false
    }
}

/// External failure handling may touch UI/controller state and is not trusted
/// to return promptly. Delivery is off the capture actor with one active call
/// and one coalesced pending error, so it cannot hold microphone lifecycle or
/// create an unbounded task backlog.
final class CoalescingCaptureFailureObserver: @unchecked Sendable {
    private struct Event: Sendable {
        let session: DictationSessionID
        let error: AudioCaptureError
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(
        label: "is.waiwai.dictation.capture-failure",
        qos: .userInteractive
    )
    private let consume: @Sendable (DictationSessionID, AudioCaptureError) -> Void
    private var pending: Event?
    private var isDraining = false

    init(
        consume: @escaping @Sendable (DictationSessionID, AudioCaptureError) -> Void
    ) {
        self.consume = consume
    }

    func submit(session: DictationSessionID, error: AudioCaptureError) {
        lock.lock()
        pending = Event(session: session, error: error)
        guard !isDraining else {
            lock.unlock()
            return
        }
        isDraining = true
        lock.unlock()
        queue.async { [self] in drain() }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let event = pending else {
                isDraining = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            consume(event.session, event.error)
        }
    }
}

/// Reaching the memory-only capture cap is a graceful stop request, not a
/// corruption failure. The callback runs off both the real-time thread and the
/// capture actor, with a process-local one-active/one-pending bound.
final class CoalescingCaptureLimitObserver: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(
        label: "is.waiwai.dictation.capture-memory-limit",
        qos: .userInteractive
    )
    private let consume: @Sendable (DictationSessionID) -> Void
    private var pending: DictationSessionID?
    private var isDraining = false

    init(consume: @escaping @Sendable (DictationSessionID) -> Void) {
        self.consume = consume
    }

    func submit(session: DictationSessionID) {
        lock.lock()
        pending = session
        guard !isDraining else {
            lock.unlock()
            return
        }
        isDraining = true
        lock.unlock()
        queue.async { [self] in drain() }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let session = pending else {
                isDraining = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            consume(session)
        }
    }
}

/// Best-effort live metering must never become part of the recording's
/// durability or recognition milestone.
///
/// There is one serial consumer for the lifetime of `MicrophoneCapture` and
/// at most one pending block. If a UI callback ever wedges, future blocks are
/// coalesced into that single slot instead of leaking one drain task and WAV
/// descriptor per dictation. The audio callback only takes a lock briefly.
///
/// The consumer gets blocks of at least `CaptureBlock.minimumSamples`, not
/// frames: an engine buffer is one block, nine I/O proc cycles are another.
final class CoalescingSampleObserver: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(
        label: "is.waiwai.dictation.capture-meter",
        qos: .userInteractive
    )
    private let consume: @Sendable ([Float]) -> Void
    private var pending: [Float]?
    /// Frames gathered toward the next block.
    private var gathering: [Float] = []
    private var isDraining = false

    init(consume: @escaping @Sendable ([Float]) -> Void) {
        self.consume = consume
    }

    /// A new take begins: the end of the last one is not part of its first
    /// block.
    func reset() {
        lock.withLock { gathering = [] }
    }

    func submit(_ samples: [Float]) {
        lock.lock()
        if gathering.isEmpty, samples.count >= CaptureBlock.minimumSamples {
            pending = samples
        } else {
            if gathering.isEmpty { gathering.reserveCapacity(2 * CaptureBlock.minimumSamples) }
            gathering.append(contentsOf: samples)
            guard gathering.count >= CaptureBlock.minimumSamples else {
                lock.unlock()
                return
            }
            pending = gathering
            gathering = []
        }
        guard !isDraining else {
            lock.unlock()
            return
        }
        isDraining = true
        lock.unlock()

        queue.async { [self] in drain() }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let samples = pending else {
                isDraining = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            consume(samples)
        }
    }
}

/// Lazy, single-flight reconstruction of a failed disk pipeline from the
/// complete bounded PCM copy. Header publication and physical durability use
/// the same process-wide gates as live recording, so one wedged filesystem
/// call can retain at most one task and descriptor of each kind.
final class MemoryRecoveryWAV: @unchecked Sendable {
    typealias WriterFactory = @Sendable (URL, Int) -> WAVWriter
    typealias Disposer = @Sendable (URL) -> Void

    private let lock = NSLock()
    private let originalURL: URL
    private let finalURL: URL
    private let partialURL: URL
    private let samples: [Float]
    private let sampleRate: Int
    private let disposition: RecordingDisposition?
    private let writerFactory: WriterFactory
    private let disposer: Disposer
    private var task: Task<URL, Error>?

    init(
        originalURL: URL,
        samples: [Float],
        sampleRate: Int,
        disposition: RecordingDisposition? = nil,
        writerFactory: @escaping WriterFactory = {
            WAVWriter(url: $0, sampleRate: $1, channels: 1)
        },
        disposer: @escaping Disposer = { RecordingFileDisposer.shared.submit($0) }
    ) {
        let finalURL = originalURL.deletingLastPathComponent().appending(
            path: "memory-recovery-\(UUID().uuidString).wav",
            directoryHint: .notDirectory
        )
        self.originalURL = originalURL
        self.finalURL = finalURL
        partialURL = finalURL.appendingPathExtension("partial")
        self.samples = samples
        self.sampleRate = sampleRate
        self.disposition = disposition
        self.writerFactory = writerFactory
        self.disposer = disposer
    }

    private static func startDate(of url: URL) -> Date? {
        if let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate { return date }
        // startActiveRecording assigns the name even if the file never opens.
        let parts = url.lastPathComponent.split(separator: "-")
        guard parts.count == 3, parts[0] == "take", let seconds = Int(parts[1]) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    func materialize() async throws -> URL {
        let work: Task<URL, Error> = lock.withLock {
            if let task { return task }
            let originalURL = originalURL
            let finalURL = finalURL
            let partialURL = partialURL
            let samples = samples
            let sampleRate = sampleRate
            let disposition = disposition
            let writerFactory = writerFactory
            let disposer = disposer
            let created = Task.detached(priority: .utility) {
                guard disposition?.isDeleted != true else {
                    throw CancellationError()
                }
                // This may be the only recording there is. The slot comes first: a take that
                // closes its file may need the gate to give its slot back.
                guard let closeReservation = await RecordingWriterCloseContainment.shared.reserveInTurn(
                    while: { disposition?.isDeleted != true }
                ) else {
                    guard disposition?.isDeleted != true else { throw CancellationError() }
                    throw AudioCaptureError.writeFailed(
                        "recording writer cleanup is still in progress"
                    )
                }
                guard await RecordingGate.writing.enter(within: RecordingWriterCloseContainment.patience) else {
                    RecordingWriterCloseContainment.shared.release(closeReservation)
                    throw AudioCaptureError.writeFailed(
                        "another audio disk write is still in progress"
                    )
                }

                // Register before any create, atomically with Delete all's
                // snapshot. If deletion won the lock, stop before touching disk.
                guard disposition?.registerForRebuild([partialURL, finalURL]) != false else {
                    RecordingWriterCloseContainment.shared.release(closeReservation)
                    RecordingGate.writing.leave()
                    throw CancellationError()
                }
                let writer = writerFactory(partialURL, sampleRate)
                let managedWriter = ManagedRecordingWriter(
                    writer: writer,
                    reservation: closeReservation
                )
                do {
                    try writer.open()
                    // `open()` is a non-cancellable syscall and may create the
                    // path after Escape or Delete all. Recheck before copying a
                    // potentially five-minute buffer; the catch path closes the
                    // descriptor and removes the registered partial.
                    guard disposition?.isDeleted != true else {
                        throw CancellationError()
                    }
                    // History dates an unfinished take by file creation. A
                    // late rebuild belongs where the person started speaking.
                    if disposition?.mayKeepFailedCopy != false,
                       let began = Self.startDate(of: originalURL) {
                        try? FileManager.default.setAttributes([.creationDate: began], ofItemAtPath: partialURL.path)
                    }
                    try writer.append(samples)
                    _ = try writer.sealForReading()
                    guard disposition?.isDeleted != true else {
                        throw CancellationError()
                    }
                    // Same-directory rename is the publication boundary. A
                    // crash or fault before this line leaves only `.partial`,
                    // which launch recovery can repair.
                    try FileManager.default.moveItem(at: partialURL, to: finalURL)
                } catch {
                    RecordingGate.writing.leave()
                    // A full disk can refuse the header or the rename when all
                    // the sound is already down. A copy that holds more of the
                    // take than its own file stays, and automatic recovery
                    // finishes it.
                    let isTheBestRecording = disposition?.isDeleted != true
                        && disposition?.mayKeepFailedCopy != false
                        && TakeFile.holdsSpeech(at: partialURL)
                        && TakeFile.seconds(at: partialURL) > TakeFile.seconds(at: originalURL)
                    if disposition?.isDeleted == true || !isTheBestRecording {
                        disposer(partialURL)
                    } else if TakeFile.holdsSpeech(at: originalURL) {
                        // Both files would come back as separate dictations.
                        disposer(originalURL)
                    }
                    managedWriter.scheduleAbandon()
                    throw error
                }
                RecordingGate.writing.leave()
                guard disposition?.isDeleted != true else {
                    managedWriter.scheduleAbandon(deleteURL: finalURL)
                    throw CancellationError()
                }

                // Whoever wants this copy waits for it, and it can be read already.
                guard RecordingGate.settling.tryEnter() else {
                    // The header and payload are already readable. Do not
                    // launch a second non-cancellable fsync behind a stalled
                    // one; close this descriptor and return the recovery copy.
                    managedWriter.scheduleAbandon()
                    return finalURL
                }
                defer { RecordingGate.settling.leave() }
                do {
                    try managedWriter.synchronizeAndClose()
                    if disposition?.isDeleted == true {
                        disposer(finalURL)
                        throw CancellationError()
                    }
                    return finalURL
                } catch {
                    // The atomic publication is already complete and readable.
                    // WAVWriter releases its descriptor even when fsync/close
                    // reports an error; retain the final as recovery evidence
                    // and surface durability only as a diagnostic failure.
                    if disposition?.isDeleted == true {
                        disposer(finalURL)
                    } else if TakeFile.holdsSpeech(at: originalURL),
                              TakeFile.seconds(at: finalURL) >= TakeFile.seconds(at: originalURL) {
                        disposer(originalURL)
                    }
                    throw error
                }
            }
            task = created
            return created
        }
        return try await work.value
    }
}

/// Cycles the device produced that never reached the capture, read from the
/// device's own sample times: each buffer should begin where the last ended.
///
/// Nothing else can see this loss. The words around it usually survive a
/// cycle or two, so it is logged rather than announced, but it is never silent.
final class DeviceContinuity: @unchecked Sendable {
    private let lock = NSLock()
    private var next: AVAudioFramePosition?
    private var missing: AVAudioFramePosition = 0
    private var sampleRate: Double = 0
    private var extraLost: Duration = .zero
    private var holes: MicrophoneHoles?
    private var onHole: (@Sendable () -> Void)?

    /// Before a microphone's first cycle. Only a MacBook's own microphone gives complete
    /// silence and a leaping clock for one reason alone: macOS has switched it off.
    func begin(with kind: MicrophoneKind, onHole: (@Sendable () -> Void)? = nil) {
        lock.withLock {
            extraLost = totalLost
            (next, missing) = (nil, 0)
            (holes, self.onHole) = (kind == .builtIn ? MicrophoneHoles() : nil, onHole)
        }
    }

    /// The same cycle as `observe`, its sound.
    func hear(_ buffer: AVAudioPCMBuffer, hostSeconds: Double?) {
        guard let first = buffer.floatChannelData?[0] else { return }
        let samples = UnsafeBufferPointer(start: first, count: Int(buffer.frameLength) * buffer.stride)
        let report: (@Sendable () -> Void)? = lock.withLock {
            holes?.hear(samples, stride: buffer.stride, sampleRate: buffer.format.sampleRate, hostSeconds: hostSeconds)
            guard let holes, holes.missing >= CapturedRecording.shortestGapWithAWord else { return nil }
            defer { onHole = nil }
            return onHole
        }
        report?()
    }

    func observe(sampleTime: AVAudioFramePosition?, frames: AVAudioFrameCount, sampleRate rate: Double) {
        guard let sampleTime else { return }
        lock.withLock {
            if let next, sampleTime > next { missing += sampleTime - next }
            next = sampleTime + AVAudioFramePosition(frames)
            sampleRate = rate
        }
    }

    /// Records a measured dead-air gap across a mid-take input replacement.
    func recordGap(_ duration: Duration) {
        guard duration > .zero else { return }
        lock.withLock { extraLost += duration }
    }

    var lost: Duration { lock.withLock { totalLost } }

    /// Under the lock.
    private var totalLost: Duration {
        let sampleLoss: Duration = sampleRate > 0 ? .seconds(Double(missing) / sampleRate) : .zero
        // The clock knows of a gap in the samples, too: the longer of the two is true.
        return max(sampleLoss, holes?.missing ?? .zero) + extraLost
    }
}

/// Lock-protected stream-health tracker shared between audio callbacks and the
/// capture actor's watchdog.
private final class RecordingStreamHealthMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var state: CaptureStreamHealth

    init(kind: MicrophoneKind = .other, thresholds: CaptureStreamHealth.Thresholds) {
        state = CaptureStreamHealth(kind: kind, startedAt: 0, thresholds: thresholds)
    }

    private func elapsed(at instant: ContinuousClock.Instant = .now) -> TimeInterval {
        let duration = origin.duration(to: instant)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    func noteStarted(kind: MicrophoneKind) {
        let now = elapsed()
        lock.withLock { state.noteInputReconfigured(kind: kind, at: now) }
    }

    func noteReconfigured(kind: MicrophoneKind, mayBeginSilent: Bool = false) {
        let now = elapsed()
        lock.withLock { state.noteInputReconfigured(kind: kind, at: now, mayBeginSilent: mayBeginSilent) }
    }

    func noteRestarted(kind: MicrophoneKind) {
        let now = elapsed()
        lock.withLock { state.noteInputRestarted(kind: kind, at: now) }
    }

    func observe(samples: [Float], at instant: ContinuousClock.Instant) {
        let now = elapsed(at: instant)
        lock.withLock { state.observe(samples: samples, at: now) }
    }

    func evaluate() -> CaptureStreamHealth.Verdict {
        let now = elapsed()
        return lock.withLock { state.evaluate(at: now) }
    }
}

/// `MicrophoneWake` for one opened microphone: its callbacks may overlap.
private final class InputWake: @unchecked Sendable {
    private let lock = NSLock()
    private var wake: MicrophoneWake

    init(kind: MicrophoneKind = .other) {
        wake = MicrophoneWake(kind: kind)
    }

    /// True once: when the microphone hears.
    func hear(_ samples: [Float]) -> Bool {
        lock.withLock { wake.hear(samples) }
    }
}

private enum InputReopenReason: Sendable {
    case formatChange
    case stallRecovery
}

private final class LiveAudioAttachment: @unchecked Sendable {
    private let lock = NSLock()
    private let boundAtInit: Bool
    private var sink: (@Sendable ([Float]) -> Void)?

    init(sink: (@Sendable ([Float]) -> Void)?, boundAtInit: Bool = false) {
        self.sink = sink
        self.boundAtInit = boundAtInit
    }

    func setSink(_ sink: (@Sendable ([Float]) -> Void)?) {
        lock.withLock {
            if sink != nil, boundAtInit { return }
            self.sink = sink
        }
    }

    func submit(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let current = lock.withLock { sink }
        current?(samples)
    }
}

/// The three raw channels of a take, kept to be joined.
///
/// What is heard while the key is held is today's path to the letter: the first
/// microphone. On real takes a live join gave no fewer wrong words than that,
/// and the join of the finished take did. So the channels only wait here, up to
/// `ThreeMicSettings.maxOfflineSeconds`, for a reading that begins at a pause
/// (`earlySound`) and for the whole take at key release (`wholeTake`). Voice
/// Lock marks the owner in the first one as the take grows, so that nobody
/// waits for it at the end.
///
/// A longer take, or one that has left in part, is joined piece by piece where the
/// session can (`PieceJoining`, `longTake`).
private final class RecordingThreeMicState: PieceJoining, @unchecked Sendable {
    private let session: any ThreeMicSession
    private let provider: any ThreeMicCaptureProvider
    private let deviceUID: String?
    /// Raw frames for one at 16 kHz.
    private let step: Int
    private let channels: Int
    private let lock = NSLock()
    private var raw: RawChannels
    private var aimed = AimedPieces()
    /// False for good once the channels are no longer the take: a pause, another
    /// device, a take past the limit.
    private var isWhole = true
    private var marks: ThreeMicMarks?
    /// How much of the take, at 16 kHz, the marks were last asked for.
    private var markedCount = 0
    private var isMarking = false
    /// Of the take, at 16 kHz: what came before the channels' first sample.
    private var before = 0

    init(
        session: any ThreeMicSession, provider: any ThreeMicCaptureProvider, deviceUID: String?,
        rawSampleRate: Int, rawChannels: Int
    ) {
        self.session = session
        self.provider = provider
        self.deviceUID = deviceUID
        step = rawSampleRate / 16_000
        channels = rawChannels
        raw = Self.nothing(channels: rawChannels, step: rawSampleRate / 16_000, joinsPieces: session.joinsPieces)
    }

    /// In pieces twice as much fits: one piece may still be read while the next is spoken.
    private static func nothing(channels: Int, step: Int, joinsPieces: Bool) -> RawChannels {
        RawChannels(channels: channels, step: step, limit: AimedPieces.longest * (joinsPieces ? 2 : 1))
    }

    /// From here on the take is the first microphone's, or another device's.
    func giveUp() {
        lock.withLock {
            isWhole = false
            raw = Self.nothing(channels: channels, step: step, joinsPieces: session.joinsPieces)
            marks = nil
        }
    }

    func noteBefore(_ samples: Int) {
        lock.withLock {
            before = samples
            raw.begin(at: samples)
            aimed = AimedPieces(from: samples)
        }
    }

    /// Keeps a buffer, before the first microphone's sound goes its way.
    func keep(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, lock.withLock({ isWhole }) else { return }
        guard let planar = Self.extractPlanarFloat32(from: buffer, expectedChannels: channels),
              lock.withLock({ isWhole && raw.hear(planar) }) else { return giveUp() }
        markOwner()
    }

    /// Asks for new marks when the take has grown by an eighth, so that a long
    /// take costs no more per second than a short one.
    private func markOwner() {
        guard session.needsVoiceLockMarks else { return }
        let first: [Float]? = lock.withLock {
            let count = isWhole ? raw.end : 0
            guard !isMarking, count - markedCount >= max(7_680, count / 8) else { return nil }
            isMarking = true
            markedCount = count
            return raw.planar[0]
        }
        guard let first else { return }
        Task.detached(priority: .utility) { [weak self, provider, deviceUID, step] in
            let found = await provider.voiceLockMarks(
                samples16k: Self.at16kHz(first, step: step), deviceUID: deviceUID
            )
            guard let self else { return }
            lock.withLock {
                isMarking = false
                if isWhole { marks = found }
            }
        }
    }

    /// The start of the take up to a pause, joined, for a reading that begins
    /// there. The take may end with that reading.
    func earlySound(_ heard: [Float]) -> [Float]? {
        let (kept, marks, before) = lock.withLock { (all, self.marks, self.before) }
        let count = heard.count - before
        guard let frames = kept.first?.count, count > 0, count * step <= frames else { return nil }
        return join(kept.map { Array($0[..<(count * step)]) }, marks: marks).map {
            Self.joined($0.sound, after: heard.prefix(before))
        }
    }

    /// The channels of a take that can be joined at once, with the lock held.
    private var all: [[Float]] { isWhole && raw.start == before && raw.end - before <= AimedPieces.longest ? raw.planar : [] }

    func piece(_ heard: [Float], from start: Int, stays: Bool) -> [Float] {
        var (pieces, before) = lock.withLock { (aimed, self.before) }
        let last = start < before ? heard.dropFirst(before - start - 1).first : nil
        let sound = pieces.sound(heard, from: start, stays: stays) { window($0, after: last) }
        if stays { keep(pieces) }
        return sound
    }

    /// `last` is what one microphone heard right before the channels began.
    private func window(_ window: Range<Int>, after last: Float?) -> (sound: [Float], signs: AimSigns?)? {
        let (planar, isFirst) = lock.withLock { (raw.sound(in: window), window.lowerBound == before) }
        guard let joined = planar.flatMap({ join($0, marks: nil) }) else { return nil }
        return (isFirst ? Self.smoothed(joined.sound, after: last) : joined.sound, joined.signs)
    }

    private func keep(_ pieces: AimedPieces) {
        lock.withLock {
            aimed = pieces
            raw.forget(before: pieces.needed(of: raw.end))
        }
    }

    /// A take that is too long to be joined at once, or has left in part: its pieces,
    /// and between them what the first microphone heard. `nil` where nothing was joined.
    func longTake(_ heard: [Float]) -> (joined: [Float], signs: [(range: Range<Int>, signs: AimSigns)])? {
        guard session.joinsPieces else { return nil }
        // Turning 48 kHz into 16 kHz holds the last moments back, the channels have them.
        let end = lock.withLock { isWhole ? max(heard.count, raw.end) : heard.count }
        var sound = piece(heard + [Float](repeating: 0, count: end - heard.count), from: 0, stays: true)
        let pieces = lock.withLock { aimed }
        giveUp()
        guard let last = pieces.pieces.last else { return nil }
        if last.range.upperBound < end { sound.removeLast(end - heard.count) }
        return (sound, pieces.signs)
    }

    /// The take from its first sample: what one microphone heard before the
    /// channels began stays in front of what they were joined to.
    private static func joined(_ sound: [Float], after beginning: ArraySlice<Float>) -> [Float] {
        Array(beginning) + smoothed(sound, after: beginning.last)
    }

    private static func smoothed(_ sound: [Float], after last: Float?) -> [Float] {
        var sound = sound, seam = ThreeMicLiveStream.FallbackSeam()
        seam.arm(lastSample: last)
        seam.smooth(&sound)
        return sound
    }

    /// The joined sound of the whole take, until now `heard` from one microphone
    /// (and optional quiet-direction enroller), `nil` where it has none.
    ///
    /// The marks may end a little before the take: on real takes the join lost
    /// nothing with the last two seconds unmarked. Only a take too short for
    /// any is marked now.
    func wholeTake(
        _ heard: [Float]
    ) async -> (joined: [Float], signs: AimSigns?, quietEnroller: ThreeMicQuietDirectionEnroller?)? {
        let (kept, ready, wasAsked, before) = lock.withLock { (all, self.marks, markedCount > 0, self.before) }
        guard let first = kept.first, first.count >= step else { return nil }
        giveUp()
        var marks = ready
        if !wasAsked, session.needsVoiceLockMarks {
            marks = await provider.voiceLockMarks(
                samples16k: Self.at16kHz(first, step: step), deviceUID: deviceUID
            )
        }
        guard let joined = join(kept, marks: marks) else { return nil }
        var quietEnroller: ThreeMicQuietDirectionEnroller?
        if session.needsVoiceLockMarks, marks?.isWhispered != true, first.count >= 24_000 * step {
            var room = ThreeMicRoom()
            room.hear(Self.at16kHz(first, step: step).map(ThreeMicSettings.raised))
            room.settle()
            if !room.isLoud {
                let session = self.session
                quietEnroller = ThreeMicQuietDirectionEnroller(generationChecked: { generation in
                    session.enrollQuietOwnerDirection(planar: kept, expectedGeneration: generation)
                })
            }
        }
        return (Self.joined(joined.sound, after: heard.prefix(before)), joined.signs, quietEnroller)
    }

    /// Not for a whispered take, unless the session was made for whispers: that one
    /// is read from one microphone.
    private func join(_ planar: [[Float]], marks: ThreeMicMarks?) -> (sound: [Float], signs: AimSigns?)? {
        guard marks?.isWhispered != true || session.joinsWhispers,
              let joined = session.joinedWithSigns(planar: planar, fddt: marks?.rows), !joined.sound.isEmpty,
              joined.sound.allSatisfy(\.isFinite) else { return nil }
        return (joined.sound.map(ThreeMicSettings.raised), joined.signs)
    }

    /// As loud as macOS makes its one channel. The join gets the raw ones: it
    /// leaves out a channel that is clipped.
    static func raise(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format.commonFormat == .pcmFormatFloat32 else { return }
        for part in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            guard let samples = part.mData?.assumingMemoryBound(to: Float.self) else { continue }
            for index in 0..<Int(part.mDataByteSize) / MemoryLayout<Float>.size {
                samples[index] = ThreeMicSettings.raised(samples[index])
            }
        }
    }

    /// The first microphone as Voice Lock hears it.
    private static func at16kHz(_ samples: [Float], step: Int) -> [Float] {
        guard step > 1, samples.count >= taps.count else { return step > 1 ? [] : samples }
        return vDSP.downsample(samples, decimationFactor: step, filter: taps)
    }

    /// A low pass at 7.2 kHz for 48 kHz: a sinc under a Hann window.
    private static let taps: [Float] = {
        let count = 63
        let raw = (0..<count).map { index -> Double in
            let at = Double(index - count / 2)
            let sinc = at == 0 ? 0.3 : sin(.pi * 0.3 * at) / (.pi * at)
            return sinc * (0.5 - 0.5 * cos(2 * .pi * Double(index + 1) / Double(count + 1)))
        }
        let sum = raw.reduce(0, +)
        return raw.map { Float($0 / sum) }
    }()

    /// Extracts planar `[channel][frame]` Float32 arrays from either interleaved
    /// or non-interleaved Float32 `AVAudioPCMBuffer`.
    static func extractPlanarFloat32(
        from buffer: AVAudioPCMBuffer,
        expectedChannels: Int
    ) -> [[Float]]? {
        let frames = Int(buffer.frameLength)
        guard frames > 0,
              buffer.format.commonFormat == .pcmFormatFloat32,
              Int(buffer.format.channelCount) == expectedChannels else {
            return nil
        }
        if !buffer.format.isInterleaved {
            guard let ptrs = buffer.floatChannelData else { return nil }
            var out: [[Float]] = []
            out.reserveCapacity(expectedChannels)
            for c in 0..<expectedChannels {
                out.append(Array(UnsafeBufferPointer(start: ptrs[c], count: frames)))
            }
            return out
        }
        // Interleaved Float32 (how Core Audio HAL delivers raw 3-ch built-in mic audio).
        let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard let first = abl.first, let rawData = first.mData else { return nil }
        let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        guard totalFloats >= frames * expectedChannels else { return nil }
        let src = rawData.assumingMemoryBound(to: Float.self)
        var out = Array(repeating: [Float](repeating: 0, count: frames), count: expectedChannels)
        for c in 0..<expectedChannels {
            out[c].withUnsafeMutableBufferPointer { dst in
                for i in 0..<frames {
                    dst[i] = src[i * expectedChannels + c]
                }
            }
        }
        return out
    }
}

/// Keeps raw 48 kHz three-microphone audio of one take in memory up to 30 s
/// when the whisper owner rule is on. Never writes to disk; freed immediately
/// past 30 s, on pause, device switch, overflow, cancel, "Delete all", or "Delete my voice".
private final class RecordingRawThreeMicState: @unchecked Sendable {
    private let lock = NSLock()
    private var raw: [[Float]] = Array(repeating: [], count: WhisperOwnerRawAudio.channelCount)
    private var isWhole = true
    private var room = ThreeMicRoom()
    private var roomSamples16k = 0
    private var decimator = ThreeMicLiveStream.Decimator48To16(channels: WhisperOwnerRawAudio.channelCount)
    /// Minimum 1.5 s at 48 kHz for quiet-room place learning (matches `ThreeMicLiveStream`).
    private static let minQuietFrames = 24_000 * 3

    func giveUp() {
        lock.withLock {
            isWhole = false
            raw = []
        }
    }

    func keep(_ buffer: AVAudioPCMBuffer, isPaused: Bool) {
        guard !isPaused else { giveUp(); return }
        guard buffer.frameLength > 0, lock.withLock({ isWhole }) else { return }
        guard Int(buffer.format.sampleRate.rounded()) == WhisperOwnerRawAudio.sampleRate,
              Int(buffer.format.channelCount) == WhisperOwnerRawAudio.channelCount,
              let planar = RecordingThreeMicState.extractPlanarFloat32(
                  from: buffer,
                  expectedChannels: WhisperOwnerRawAudio.channelCount
              ) else {
            giveUp()
            return
        }
        let frames = planar[0].count
        let kept = lock.withLock { () -> Bool in
            guard isWhole, raw[0].count + frames <= WhisperOwnerRawAudio.maxFrames else {
                isWhole = false
                raw = []
                return false
            }
            for ch in 0..<WhisperOwnerRawAudio.channelCount {
                raw[ch].append(contentsOf: planar[ch])
            }
            let remainingRoom = ThreeMicLookBack.most - roomSamples16k
            if remainingRoom > 0 {
                let dec = decimator.pushPlanar(planar, refChannel: 0)
                if !dec.isEmpty {
                    let slice = dec.count > remainingRoom ? Array(dec.prefix(remainingRoom)) : dec
                    room.hear(slice.map(ThreeMicSettings.raised))
                    roomSamples16k += slice.count
                }
            }
            return true
        }
        if !kept { giveUp() }
    }

    func finish(allowQuietPlace: Bool) -> WhisperOwnerRawAudio? {
        let snapshot: (channels: [[Float]], isQuiet: Bool)? = lock.withLock {
            defer {
                isWhole = false
                raw = []
            }
            guard isWhole, raw.count == WhisperOwnerRawAudio.channelCount,
                  let frames = raw.first?.count, frames > 0,
                  frames <= WhisperOwnerRawAudio.maxFrames else {
                return nil
            }
            room.settle()
            let isQuiet = allowQuietPlace && !room.isLoud && frames >= Self.minQuietFrames
            return (raw, isQuiet)
        }
        guard let snapshot else { return nil }
        return WhisperOwnerRawAudio(
            channels: snapshot.channels,
            sampleRate: WhisperOwnerRawAudio.sampleRate,
            isQuietRoom: snapshot.isQuiet
        )
    }
}

/// Lock-protected wrapper around pure `ThreeMicLiveStream.FallbackSeam`, shared
/// between the live three-mic flush and the replacement one-microphone handler.
private final class RecordingFallbackSeam: @unchecked Sendable {
    private let lock = NSLock()
    private var seam = ThreeMicLiveStream.FallbackSeam()

    func arm(lastSample: Float?) {
        lock.withLock { seam.arm(lastSample: lastSample) }
    }

    func smooth(_ samples: inout [Float]) {
        guard lock.withLock({ seam.isArmed }) else { return }
        lock.withLock { seam.smooth(&samples) }
    }
}

/// Lock-protected wrapper around pure `ThreeMicSeamClock`, shared between the
/// pre-seam and post-seam handlers and the reopen lane so every mid-take device
/// change keeps one monotonic clock (gap in time -> silence of same length;
/// never an overlap).
private final class RecordingSeamClock: @unchecked Sendable {
    private let lock = NSLock()
    private var clock = ThreeMicSeamClock()

    func recordDelivered(startHostSeconds: Double?, durationSeconds: Double) {
        lock.withLock {
            clock.recordDelivered(startHostSeconds: startHostSeconds, durationSeconds: durationSeconds)
        }
    }

    func markSeamOpened() {
        lock.withLock { clock.markSeamOpened() }
    }

    func alignPostSeamBuffer(
        startHostSeconds: Double?,
        sampleCount16k: Int
    ) -> ThreeMicSeamClock.Alignment {
        lock.withLock {
            clock.alignPostSeamBuffer(startHostSeconds: startHostSeconds, sampleCount16k: sampleCount16k)
        }
    }
}

/// Cancellable token for one in-flight mid-take reopen attempt, letting
/// release, Escape, sleep, or deadline timeout abort retry sleeps immediately
/// and reject any late open result without leaking a started microphone.
private final class RecordingReopenAttempt: @unchecked Sendable {
    private enum State {
        case active
        case cancelled
        case completed
    }

    let id = UUID()
    private let lock = NSLock()
    private var state: State = .active
    private let wake = DispatchSemaphore(value: 0)

    var isCancelled: Bool { lock.withLock { state == .cancelled } }

    /// Transitions `.active -> .cancelled`. Returns `false` if already
    /// completed or cancelled, preventing a racing timeout after install.
    @discardableResult
    func cancel() -> Bool {
        let transitioned: Bool = lock.withLock {
            guard state == .active else { return false }
            state = .cancelled
            return true
        }
        if transitioned { wake.signal() }
        return transitioned
    }

    /// Atomically claims completion before installing the replacement input
    /// so a racing deadline timer cannot fire a spurious disconnect.
    func tryComplete() -> Bool {
        lock.withLock {
            guard state == .active else { return false }
            state = .completed
            return true
        }
    }

    /// Waits up to `delay`, returning `false` immediately if cancelled.
    func wait(_ delay: Duration) -> Bool {
        guard !isCancelled else { return false }
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        let nanos = max(1, Int(seconds * 1_000_000_000))
        _ = wake.wait(timeout: .now() + .nanoseconds(nanos))
        return !isCancelled
    }
}

/// Lazy converter cache used only when a raw multi-channel stream unexpectedly
/// delivers a mismatched sample rate or channel count before Core Audio's
/// format-change listener reopens the input.
private final class RecordingFallbackConverterCache: @unchecked Sendable {
    private let lock = NSLock()
    private var key: (sampleRate: Double, channels: UInt32, interleaved: Bool)?
    private var converter: AVAudioConverter?

    func converter(
        for format: AVAudioFormat,
        target: AVAudioFormat,
        factory: MicrophoneCapture.ConverterFactory
    ) throws -> AVAudioConverter? {
        let nextKey = (format.sampleRate, format.channelCount, format.isInterleaved)
        if let cached: (found: Bool, converter: AVAudioConverter?) = lock.withLock({
            guard let key, key == nextKey else { return nil }
            return (true, converter)
        }), cached.found {
            return cached.converter
        }
        let created = try MicrophoneCapture.converter(from: format, to: target, factory: factory)
        lock.withLock {
            key = nextKey
            converter = created
        }
        return created
    }
}

/// Thread-safe live three-microphone coordinator for one active take.
///
/// Wraps pure `ThreeMicLiveStream` (`ore_mics_live`) under a short lock:
/// streams raw 3-channel buffers straight into raised 16 kHz mono joined audio,
/// forwards Voice Lock marks already computed elsewhere (e.g. VoiceCleaner) or
/// falls back to bounded periodic `voiceLockMarks`, and flushes only the
/// final <= 96 ms overlap-add tail at key release or mid-take device fallback.
private final class RecordingLiveThreeMicState: @unchecked Sendable {
    let takeID: DictationSessionID
    private let provider: any ThreeMicCaptureProvider
    private let deviceUID: String?
    private let preRoll: ThreeMicColdStartPreRoll?
    private let lock = NSLock()
    private var stream: ThreeMicLiveStream
    private var markTask: Task<Void, Never>?
    private var firstRawAt: ContinuousClock.Instant?
    private var firstRawHostSeconds: Double?
    private var didReportFirstFrame = false
    private var didConsumePreRoll = false
    /// Of the take, at 16 kHz: what came before the joiner's first sample.
    private var before = 0

    init(
        session: any ThreeMicLiveSession,
        takeID: DictationSessionID,
        provider: any ThreeMicCaptureProvider,
        deviceUID: String?,
        preRoll: ThreeMicColdStartPreRoll? = nil
    ) {
        self.takeID = takeID
        self.provider = provider
        self.deviceUID = deviceUID
        self.preRoll = preRoll
        self.stream = ThreeMicLiveStream(session: session, takeID: takeID)
    }

    /// Consumes cold-start activation-tap pre-roll at most once, trimmed strictly
    /// before `beforeHostSeconds` (or all buffered pre-roll when `nil`).
    func takePreRollOnce(beforeHostSeconds: Double?) -> ThreeMicColdStartPreRoll.Snapshot {
        let shouldConsume: Bool = lock.withLock {
            guard !didConsumePreRoll else { return false }
            didConsumePreRoll = true
            return true
        }
        guard shouldConsume, let preRoll else {
            return ThreeMicColdStartPreRoll.Snapshot(samples16k: [], firstHostSeconds: nil)
        }
        return preRoll.takeNonOverlappingPrefix(beforeHostSeconds: beforeHostSeconds)
    }

    func noteBefore(_ samples: Int) {
        lock.withLock { before += samples }
    }

    /// The start of the take up to a pause, joined with what is known by now.
    func earlySound(_ heard: [Float]) -> [Float]? {
        // The person may already speak on: the join is done beside the running one.
        let (stream, before) = lock.withLock {
            self.stream.settleRoom()
            return (self.stream, self.before)
        }
        return stream.lookBack(of: heard.count - before).flatMap {
            ThreeMicLookBack.joined(heard, again: $0, from: before)
        }
    }

    /// The take heard again at its end, once `flushForTakeEnd` let the last samples out.
    var lookedBackAtEnd: RecordingContext.LookedBack? {
        lock.withLock {
            stream.lookedBackAtEnd.map {
                .init(again: $0, before: before, count: before + stream.inputSamples16k, isJoined: stream.joinsAgain)
            }
        }
    }

    var quietDirectionEnroller: ThreeMicQuietDirectionEnroller? {
        lock.withLock { stream.quietDirectionEnroller }
    }

    var isSoundJoined: Bool {
        lock.withLock { stream.isSoundJoined }
    }

    var lastRawReference16k: [Float] {
        lock.withLock { stream.lastRawReference16k }
    }

    func registerExternalMarkConsumer() {
        let takeID = takeID
        provider.registerLiveMarkConsumer(for: takeID) { [weak self] firstStep, fddt in
            self?.acceptExternalFDDT(for: takeID, firstStep: firstStep, fddt: fddt)
        }
    }

    func acceptExternalFDDT(for takeID: DictationSessionID, firstStep: Int, fddt: [Float]) {
        guard takeID == self.takeID else { return }
        lock.withLock {
            // The cleaner starts at the first committed sample. The array starts
            // after the mono prefix, often between 80 ms rows. Let the array
            // request its own rows and whisper decision on its own sound.
            guard before == 0 else { return }
            _ = stream.pushExternalFDDT(for: takeID, firstStep: firstStep, fddt: fddt)
        }
    }

    func noteRawArrival(
        at instant: ContinuousClock.Instant,
        hostSeconds: Double?
    ) -> (isFirst: Bool, at: ContinuousClock.Instant, hostSeconds: Double?) {
        lock.withLock {
            if firstRawAt == nil {
                firstRawAt = instant
                firstRawHostSeconds = hostSeconds
            }
            if !didReportFirstFrame {
                didReportFirstFrame = true
                return (true, firstRawAt ?? instant, firstRawHostSeconds)
            }
            return (false, firstRawAt ?? instant, firstRawHostSeconds)
        }
    }

    var initialFrameStamp: (at: ContinuousClock.Instant?, hostSeconds: Double?) {
        lock.withLock { (firstRawAt, firstRawHostSeconds) }
    }

    var lastEmittedSample: Float? {
        lock.withLock { stream.lastEmittedSample }
    }

    var isUsingJoiner: Bool {
        lock.withLock { stream.isUsingJoiner }
    }

    /// At 16 kHz, joined and still in the joiner.
    var heardSamples: Int {
        lock.withLock { stream.inputSamples16k }
    }

    /// Digital silence in the format of `buffer`, `samples` long at 16 kHz.
    static func silence(like buffer: AVAudioPCMBuffer, samples: Int) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount((Double(samples) * buffer.format.sampleRate / 16_000).rounded())
        guard frames > 0, let silence = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: frames) else {
            return nil
        }
        silence.frameLength = frames
        for channel in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
            if let bytes = channel.mData { memset(bytes, 0, Int(channel.mDataByteSize)) }
        }
        return silence
    }

    /// Copies frames in `range` from a Float32 buffer (interleaved or planar)
    /// when a buffer crosses a host-clock pause or resume boundary.
    static func slice(_ buffer: AVAudioPCMBuffer, range: Range<Int>) -> AVAudioPCMBuffer? {
        let total = Int(buffer.frameLength)
        let lo = max(0, min(total, range.lowerBound))
        let hi = max(lo, min(total, range.upperBound))
        let count = hi - lo
        guard count > 0, buffer.format.commonFormat == .pcmFormatFloat32 else { return nil }
        if lo == 0, hi == total { return buffer }
        guard let copy = AVAudioPCMBuffer(
            pcmFormat: buffer.format,
            frameCapacity: AVAudioFrameCount(count)
        ) else { return nil }
        copy.frameLength = AVAudioFrameCount(count)
        let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return nil }
        let srcList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return nil }
        let byteOffset = lo * bytesPerFrame
        let byteCount = count * bytesPerFrame
        for idx in 0..<srcList.count {
            guard let srcData = srcList[idx].mData,
                  let dstData = dstList[idx].mData,
                  byteOffset + byteCount <= Int(srcList[idx].mDataByteSize),
                  byteCount <= Int(dstList[idx].mDataByteSize) else {
                return nil
            }
            memcpy(dstData, srcData.advanced(by: byteOffset), byteCount)
        }
        return copy
    }

    func process(_ buffer: AVAudioPCMBuffer, isPause: Bool) -> ThreeMicLiveStream.ProcessResult {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return .samples([]) }
        guard buffer.format.commonFormat == .pcmFormatFloat32 else {
            return lock.withLock {
                let wasJoining = stream.isUsingJoiner
                let bridge = stream.flushForDeviceFallback()
                return .formatMismatchFallback(
                    bridge: bridge,
                    seamAnchor: wasJoining ? (bridge.last ?? stream.lastEmittedSample) : nil
                )
            }
        }
        let rate = Int(buffer.format.sampleRate.rounded())
        let channels = Int(buffer.format.channelCount)

        let result: ThreeMicLiveStream.ProcessResult
        if buffer.format.isInterleaved {
            let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            if let first = abl.first, let rawData = first.mData {
                let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                let ptr = rawData.assumingMemoryBound(to: Float.self)
                let buf = UnsafeBufferPointer(start: ptr, count: totalFloats)
                result = lock.withLock {
                    stream.processInterleaved(buf, frames: frames, sampleRate: rate, channels: channels, isPause: isPause)
                }
            } else {
                result = lock.withLock {
                    let wasJoining = stream.isUsingJoiner
                    let bridge = stream.flushForDeviceFallback()
                    return .formatMismatchFallback(
                        bridge: bridge,
                        seamAnchor: wasJoining ? (bridge.last ?? stream.lastEmittedSample) : nil
                    )
                }
            }
        } else if let ptrs = buffer.floatChannelData {
            var planar: [[Float]] = []
            planar.reserveCapacity(channels)
            for c in 0..<channels {
                planar.append(Array(UnsafeBufferPointer(start: ptrs[c], count: frames)))
            }
            result = lock.withLock {
                stream.processPlanar(planar, sampleRate: rate, isPause: isPause)
            }
        } else {
            result = lock.withLock {
                let wasJoining = stream.isUsingJoiner
                let bridge = stream.flushForDeviceFallback()
                return .formatMismatchFallback(
                    bridge: bridge,
                    seamAnchor: wasJoining ? (bridge.last ?? stream.lastEmittedSample) : nil
                )
            }
        }

        if !isUsingJoiner {
            provider.unregisterLiveMarkConsumer(for: takeID)
        } else if case let .samples(emitted) = result, !emitted.isEmpty {
            scheduleMarksIfNeeded()
        }
        return result
    }

    func flushForTakeEnd() -> [Float] {
        provider.unregisterLiveMarkConsumer(for: takeID)
        let (flushed, task): ([Float], Task<Void, Never>?) = lock.withLock {
            let t = markTask
            markTask = nil
            return (stream.flushForTakeEnd(), t)
        }
        task?.cancel()
        return flushed
    }

    func flushForDeviceFallback() -> [Float] {
        provider.unregisterLiveMarkConsumer(for: takeID)
        let (flushed, task): ([Float], Task<Void, Never>?) = lock.withLock {
            let t = markTask
            markTask = nil
            return (stream.flushForDeviceFallback(), t)
        }
        task?.cancel()
        return flushed
    }

    func close() {
        provider.unregisterLiveMarkConsumer(for: takeID)
        preRoll?.discard()
        let task: Task<Void, Never>? = lock.withLock {
            didConsumePreRoll = true
            stream.close()
            let t = markTask
            markTask = nil
            return t
        }
        task?.cancel()
    }

    private func scheduleMarksIfNeeded() {
        let request: (baseStep: Int, samples: [Float])? = lock.withLock {
            stream.nextMarkRequest()
        }
        guard let request else { return }
        let takeID = takeID
        let task = Task.detached(priority: .utility) { [weak self, provider, deviceUID, takeID] in
            let marks = await provider.voiceLockMarks(
                samples16k: request.samples,
                deviceUID: deviceUID
            )
            guard !Task.isCancelled, let self, self.takeID == takeID else { return }
            self.lock.withLock {
                _ = self.stream.completeMarkRequest(for: takeID, baseStep: request.baseStep, marks: marks)
            }
        }
        lock.withLock {
            markTask = task
        }
    }
}

private final class RecordingContext: @unchecked Sendable {
    let id: UUID
    let session: DictationSessionID
    let disposition: RecordingDisposition
    let url: URL
    let targetFormat: AVAudioFormat
    let pcm: RecordingPCMBuffer
    let conversionSequencer: RecordingTapConversionSequencer
    let captureFailure: RecordingCaptureFailureLedger
    let diskAttachment: RecordingDiskAttachment
    /// Ships finished pieces to the engine while the take is still running.
    let segmentAttachment: RecordingSegmentAttachment
    /// Ships ordered committed 16 kHz PCM frames for incremental mel extraction.
    let liveAudioAttachment: LiveAudioAttachment
    let shutdownLease: RecordingEngineShutdownLease
    let freezeRecoveryLease: RecordingFreezeRecoveryLease
    let startedAt: ContinuousClock.Instant
    let continuity: DeviceContinuity
    let streamHealth: RecordingStreamHealthMonitor
    let fallbackSeam: RecordingFallbackSeam
    let seamClock: RecordingSeamClock
    let pauseGate: CapturePauseGate
    private let isThreeMicTake: OSAllocatedUnfairLock<Bool>
    var isThreeMicFeatureEnabled: Bool { isThreeMicTake.withLock { $0 } }
    let threeMicSeal = ThreeMicTakeSeal()
    let makeHandler: @Sendable (AVAudioConverter?, Bool, MicrophoneKind) -> StampedCaptureHandler
    let onLost: @Sendable () -> Void
    private let threeMicLock = NSLock()
    private var _ringOverflowed = false
    private var _threeMicState: RecordingThreeMicState?
    var threeMicState: RecordingThreeMicState? {
        get { threeMicLock.withLock { _threeMicState } }
        set { threeMicLock.withLock { _threeMicState = newValue } }
    }
    private var _liveThreeMicState: RecordingLiveThreeMicState?
    var liveThreeMicState: RecordingLiveThreeMicState? {
        get { threeMicLock.withLock { _liveThreeMicState } }
        set { threeMicLock.withLock { _liveThreeMicState = newValue } }
    }
    private var _rawThreeMicState: RecordingRawThreeMicState?
    var rawThreeMicState: RecordingRawThreeMicState? {
        get { threeMicLock.withLock { _rawThreeMicState } }
        set { threeMicLock.withLock { _rawThreeMicState = newValue } }
    }
    func takeRawThreeMicState() -> RecordingRawThreeMicState? {
        threeMicLock.withLock {
            defer { _rawThreeMicState = nil }
            return _rawThreeMicState
        }
    }
    func discardRawThreeMic(provider: (any ThreeMicCaptureProvider)?) {
        takeRawThreeMicState()?.giveUp()
        provider?.unregisterRawAudioDiscard(for: session)
    }

    /// See `hearBeginning`. For a take that ends, or goes on with another
    /// microphone, before the array's first cycle.
    private var _beginning: (@Sendable (AVAudioTime?, CapturePauseStamp?) -> Void)?

    /// What the activation tap heard before the array's first cycle goes the way
    /// of every other sound of the take, through `hears`: once, and ahead of that
    /// cycle, or all of it where there is none. The live joiner takes it itself.
    func hearBeginning(
        _ preRoll: ThreeMicColdStartPreRoll?, by hears: @escaping StampedCaptureHandler
    ) -> @Sendable (AVAudioTime?, CapturePauseStamp?) -> Void {
        let threeMic = threeMicState, pauseGate = pauseGate, fallbackSeam = fallbackSeam, format = targetFormat
        let beginning: @Sendable (AVAudioTime?, CapturePauseStamp?) -> Void = { cycle, stamp in
            guard let preRoll else { return }
            let cycleStart: Double? = cycle.flatMap {
                $0.isHostTimeValid && $0.hostTime > 0 ? LipMonotonicClock.hostTimeSeconds(for: $0.hostTime) : nil
            }
            let heard = preRoll.takeNonOverlappingPrefix(beforeHostSeconds: cycleStart)
            let count = heard.samples16k.count
            guard count > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let samples = buffer.floatChannelData?[0] else { return }
            samples.update(from: heard.samples16k, count: count)
            buffer.frameLength = AVAudioFrameCount(count)
            // Without a time of its own it ended where the array began. 0 is no time.
            let start = heard.firstHostSeconds ?? cycleStart.map { $0 - Double(count) / 16_000 }
            hears(buffer, AVAudioTime(hostTime: start.map { AVAudioTime.hostTime(forSeconds: $0) } ?? 0), stamp)
            let admitted = pauseGate.committedSampleCount
            threeMic?.noteBefore(admitted)
            if admitted == count { fallbackSeam.arm(lastSample: heard.samples16k.last) }
        }
        threeMicLock.withLock { _beginning = beginning }
        return beginning
    }

    func recordRingOverflow() {
        threeMicLock.withLock { _ringOverflowed = true }
    }

    var didRingOverflow: Bool {
        threeMicLock.withLock { _ringOverflowed }
    }

    /// What the joiner heard again at the key, and the take it belongs to.
    struct LookedBack {
        let again: [Float], before: Int, count: Int
        /// `false`: it is one microphone's.
        let isJoined: Bool
    }
    private var _wasJoinedLive = false
    /// Whether a joiner made some of this take's running sound.
    var wasJoinedLive: Bool { threeMicLock.withLock { _wasJoinedLive } }
    private var _lookedBack: LookedBack?
    var lookedBack: LookedBack? {
        get { threeMicLock.withLock { _lookedBack } }
        set { threeMicLock.withLock { _lookedBack = newValue } }
    }
    private var _quietDirectionEnroller: ThreeMicQuietDirectionEnroller?
    func setQuietDirectionEnroller(_ enroller: ThreeMicQuietDirectionEnroller?) {
        let old: ThreeMicQuietDirectionEnroller? = threeMicLock.withLock {
            defer { _quietDirectionEnroller = enroller }
            return _quietDirectionEnroller
        }
        old?.discard()
    }
    func takeQuietDirectionEnroller() -> ThreeMicQuietDirectionEnroller? {
        threeMicLock.withLock {
            defer { _quietDirectionEnroller = nil }
            return _quietDirectionEnroller
        }
    }

    func takeLiveThreeMicState() -> RecordingLiveThreeMicState? {
        threeMicLock.withLock {
            defer { _liveThreeMicState = nil }
            return _liveThreeMicState
        }
    }

    /// Executes the single live-joiner flush + append step while the caller
    /// holds `.execute` on `threeMicSeal`. Caller MUST invoke
    /// `threeMicSeal.finishFlush()` immediately after this returns.
    /// Returns `true` if the memory-only hard limit was reached.
    func flushLiveThreeMicLocked(
        forDeviceFallback: Bool,
        sampleObserver: CoalescingSampleObserver,
        onMemoryLimitReached: @Sendable () -> Void
    ) -> Bool {
        let beginning = threeMicLock.withLock { _beginning }
        beginning?(nil, nil)
        guard let live = takeLiveThreeMicState() else { return false }
        if live.isSoundJoined { threeMicLock.withLock { _wasJoinedLive = true } }
        let preRollSnap = live.takePreRollOnce(beforeHostSeconds: nil)
        let pendingPreRoll: [Float]
        if !preRollSnap.samples16k.isEmpty {
            seamClock.recordDelivered(
                startHostSeconds: preRollSnap.firstHostSeconds,
                durationSeconds: Double(preRollSnap.samples16k.count) / 16_000.0
            )
            pendingPreRoll = pauseGate.admit(
                preRollSnap.samples16k,
                sampleRate: 16_000,
                bufferStartHostSeconds: preRollSnap.firstHostSeconds
            )
        } else {
            pendingPreRoll = []
        }
        guard live.isUsingJoiner || !pendingPreRoll.isEmpty else {
            if forDeviceFallback {
                fallbackSeam.arm(lastSample: live.lastEmittedSample)
            }
            live.close()
            return false
        }
        let flushInput = pcm.installInput()
        guard let frame = pcm.beginFrame(sampleTime: nil, input: flushInput) else {
            // Admission closed (e.g. concurrent technical containment): keep the
            // tail in recovery unless Escape requested deletion.
            if disposition.state != .deleteRequested {
                var tail = pendingPreRoll
                if live.isUsingJoiner {
                    tail.append(contentsOf: live.flushForTakeEnd())
                } else {
                    live.close()
                }
                if !tail.isEmpty {
                    let append = diskAttachment.appendRecoveredTail(
                        tail,
                        at: live.initialFrameStamp.at ?? .now,
                        to: pcm
                    )
                    if append.didReachHardLimit {
                        onMemoryLimitReached()
                        return true
                    }
                }
            } else {
                live.close()
            }
            return false
        }
        defer { pcm.endFrame() }
        var didRunFlush = false
        let outcome: (committed: [Float], hitLimit: Bool) = (try? conversionSequencer.perform(frame: frame) {
            didRunFlush = true
            var tail = pendingPreRoll
            if live.isUsingJoiner {
                tail.append(contentsOf: forDeviceFallback ? live.flushForDeviceFallback() : live.flushForTakeEnd())
            } else {
                live.close()
            }
            if forDeviceFallback {
                fallbackSeam.arm(lastSample: tail.last ?? live.lastEmittedSample)
            }
            if tail.isEmpty {
                if !forDeviceFallback { setQuietDirectionEnroller(live.quietDirectionEnroller) }
                return ([], false)
            }
            let now = ContinuousClock.now
            let stamp = live.initialFrameStamp
            let append = diskAttachment.append(
                tail,
                frame: frame,
                at: stamp.at ?? now,
                to: pcm
            )
            guard !append.wasRejected else { return ([], false) }
            if pendingPreRoll.isEmpty { lookedBack = live.lookedBackAtEnd }
            if !forDeviceFallback { setQuietDirectionEnroller(live.quietDirectionEnroller) }
            let committed = append.committedSamples ?? []
            if !committed.isEmpty {
                segmentAttachment.submit(committed)
                liveAudioAttachment.submit(committed)
            }
            if append.didReachHardLimit {
                conversionSequencer.cancelPending()
                diskAttachment.closeForMemoryLimit()
                onMemoryLimitReached()
                return (committed, true)
            }
            return (committed, false)
        }) ?? ([], false)
        if !didRunFlush {
            // Sequencer was cancelled by concurrent containment/abort while waiting
            // for an earlier turn; keep the tail for recovery unless Escape won.
            if disposition.state != .deleteRequested {
                var tail = pendingPreRoll
                if live.isUsingJoiner {
                    tail.append(contentsOf: live.flushForTakeEnd())
                } else {
                    live.close()
                }
                if !tail.isEmpty {
                    let append = diskAttachment.appendRecoveredTail(
                        tail,
                        at: live.initialFrameStamp.at ?? .now,
                        to: pcm
                    )
                    if append.didReachHardLimit {
                        onMemoryLimitReached()
                        return true
                    }
                }
            } else {
                live.close()
            }
            return false
        }
        if !outcome.committed.isEmpty {
            sampleObserver.submit(outcome.committed)
        }
        return outcome.hitLimit
    }

    /// Transfers the live joiner into technical recovery: waits for any
    /// in-flight replacement flush or flushes the joiner once into both PCM and
    /// disk before recovery snapshots PCM or closes the disk pipeline.
    func flushLiveThreeMicForRecovery() async {
        let claim = await threeMicSeal.claimOrWaitForFlush(reason: .technicalRecovery)
        guard claim == .execute else { return }
        defer { threeMicSeal.finishFlush() }
        guard let live = takeLiveThreeMicState() else { return }
        guard disposition.state != .deleteRequested else {
            live.close()
            return
        }
        let preRollSnap = live.takePreRollOnce(beforeHostSeconds: nil)
        var tail: [Float]
        if !preRollSnap.samples16k.isEmpty {
            tail = pauseGate.admit(
                preRollSnap.samples16k,
                sampleRate: 16_000,
                bufferStartHostSeconds: preRollSnap.firstHostSeconds
            )
        } else {
            tail = []
        }
        if live.isUsingJoiner {
            tail.append(contentsOf: live.flushForTakeEnd())
        } else {
            live.close()
        }
        guard !tail.isEmpty, disposition.state != .deleteRequested else { return }
        _ = diskAttachment.appendRecoveredTail(
            tail,
            at: live.initialFrameStamp.at ?? .now,
            to: pcm
        )
    }

    /// Destructive abort (Escape / cancel): seals immediately without waiting
    /// and closes the live joiner if no flush currently owns it.
    func abortLiveThreeMic() {
        if threeMicSeal.abort() {
            takeLiveThreeMicState()?.close()
        }
    }

    // Actor-isolated state for in-take reconfiguration and liveness checks.
    var isReopeningInput = false
    var pendingFormatChange = false
    var formatReconfigurationCount = 0
    var watchdogTask: Task<Void, Never>?
    var reopenTimeoutTask: Task<Void, Never>?
    var activeReopenAttempt: RecordingReopenAttempt?

    func cancelReopenTimers() {
        reopenTimeoutTask?.cancel()
        reopenTimeoutTask = nil
        activeReopenAttempt?.cancel()
        activeReopenAttempt = nil
    }

    init(
        id: UUID,
        session: DictationSessionID,
        disposition: RecordingDisposition,
        url: URL,
        targetFormat: AVAudioFormat,
        pcm: RecordingPCMBuffer,
        conversionSequencer: RecordingTapConversionSequencer,
        captureFailure: RecordingCaptureFailureLedger,
        diskAttachment: RecordingDiskAttachment,
        segmentAttachment: RecordingSegmentAttachment,
        liveAudioAttachment: LiveAudioAttachment,
        shutdownLease: RecordingEngineShutdownLease,
        freezeRecoveryLease: RecordingFreezeRecoveryLease,
        startedAt: ContinuousClock.Instant,
        continuity: DeviceContinuity,
        streamHealth: RecordingStreamHealthMonitor,
        fallbackSeam: RecordingFallbackSeam,
        seamClock: RecordingSeamClock,
        pauseGate: CapturePauseGate,
        isThreeMicTake: OSAllocatedUnfairLock<Bool>,
        makeHandler: @escaping @Sendable (AVAudioConverter?, Bool, MicrophoneKind) -> StampedCaptureHandler,
        onLost: @escaping @Sendable () -> Void
    ) {
        self.continuity = continuity
        self.streamHealth = streamHealth
        self.fallbackSeam = fallbackSeam
        self.seamClock = seamClock
        self.pauseGate = pauseGate
        self.isThreeMicTake = isThreeMicTake
        self.makeHandler = makeHandler
        self.onLost = onLost
        self.id = id
        self.session = session
        self.disposition = disposition
        self.url = url
        self.targetFormat = targetFormat
        self.pcm = pcm
        self.conversionSequencer = conversionSequencer
        self.captureFailure = captureFailure
        self.diskAttachment = diskAttachment
        self.segmentAttachment = segmentAttachment
        self.liveAudioAttachment = liveAudioAttachment
        self.shutdownLease = shutdownLease
        self.freezeRecoveryLease = freezeRecoveryLease
        self.startedAt = startedAt
    }
}

private struct RecordingPendingStart {
    let reservation: RecordingEngineStartReservation
    let context: RecordingContext
}

/// Pure identity predicate shared with the concurrency regression test. URL
/// alone is not enough: an old delayed callback must match the exact internal
/// session token before it may reach live failure UI.
func isCurrentRecordingSession(
    activeID: UUID?,
    activeURL: URL?,
    reportedID: UUID,
    reportedURL: URL
) -> Bool {
    activeID == reportedID && activeURL == reportedURL
}

func captureRequestMatches(
    activeSession: DictationSessionID,
    activeURL: URL,
    expectedSession: DictationSessionID?,
    expectedURL: URL?
) -> Bool {
    let sessionMatches = expectedSession.map { activeSession == $0 } ?? true
    let urlMatches = expectedURL.map { activeURL == $0 } ?? true
    return sessionMatches && urlMatches
}

func recordingStartMayAdopt(
    pendingID: UUID?,
    pendingSession: DictationSessionID?,
    pendingURL: URL?,
    completedID: UUID,
    completedSession: DictationSessionID,
    completedURL: URL,
    disposition: RecordingDisposition.State,
    isTombstoned: Bool
) -> Bool {
    !isTombstoned
        && disposition == .active
        && pendingID == completedID
        && pendingSession == completedSession
        && pendingURL == completedURL
}

enum RecordingAdmissionDecision: Equatable {
    case accept
    case reject
    case supersedeDestructively
    case supersedeTechnically
}

/// Controller state may publish idle before its asynchronous contain/abort
/// message enters the capture actor. The disposition is the synchronous causal
/// handoff: only a strictly newer token may reclaim an old context, and only
/// after the old owner has irrevocably selected delete or background recovery.
func recordingAdmissionDecision(
    activeSession: DictationSessionID?,
    activeDisposition: RecordingDisposition.State?,
    requestedSession: DictationSessionID
) -> RecordingAdmissionDecision {
    guard let activeSession, let activeDisposition else { return .accept }
    guard activeSession < requestedSession else { return .reject }
    switch activeDisposition {
    case .deleteRequested:
        return .supersedeDestructively
    case .keepInBackground:
        return .supersedeTechnically
    case .active, .published:
        return .reject
    }
}

/// Capture actors only detach ownership. Filesystem unlink and descriptor
/// closure happen elsewhere so a wedged volume cannot hold microphone state.
private func abandonRecordingWriter(
    _ writer: WAVWriter,
    managedWriter: ManagedRecordingWriter?,
    deleteURL: URL? = nil
) {
    if let managedWriter {
        managedWriter.scheduleAbandon(deleteURL: deleteURL)
        return
    }
    if let deleteURL { RecordingFileDisposer.shared.submit(deleteURL) }
    // Compatibility-only writers in unit tests predate production lifecycle
    // reservations. Every production open carries `ManagedRecordingWriter`.
    Task.detached(priority: .utility) { writer.abandonForRecovery() }
}

/// Run blocking file work off Swift's cooperative pool.
///
/// `synchronizeAndClose` reaches `fsync(2)`, a non-cancellable kernel call that
/// takes as long as the disk takes. It was launched with `Task.detached`, which
/// is the cooperative pool — one thread per core, and a thread blocked there is
/// not yielded but lost. It is created at the instant recognition begins, and
/// recognition is suspended on that same pool.
///
/// This is the same defect as the audio teardown, in the same file, and it is
/// fixed the same way: anything that may wait on a disk goes here.
private let recordingDiskQueue = DispatchQueue(
    label: "is.waiwai.dictation.recording-disk",
    qos: .utility
)

/// The async face of that queue.
func onRecordingDisk<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        recordingDiskQueue.async {
            continuation.resume(with: Result { try work() })
        }
    }
}

/// Detach disk finalization from the live capture actor. The readable task
/// drains and seals; the durable task performs the potentially slow fsync.
/// Neither task owns microphone state, so an old completion cannot touch a
/// later session.
func finalizeCapturedRecording(
    url: URL,
    writer: WAVWriter,
    managedWriter: ManagedRecordingWriter? = nil,
    disk: RecordingDiskState,
    sink: FrameSink,
    frozen: FrozenPCM,
    sampleRate: Double,
    startupLatency: Duration? = nil,
    lostAudio: Duration? = nil,
    microphone: TakeMicrophone? = nil,
    disposition: RecordingDisposition = RecordingDisposition(),
    consumedSampleCount: Int = 0
) -> CapturedRecording {
    let drain = sink.seal()
    // The drain issues up to 64 synchronous file writes and the seal rewrites
    // the WAV header — both blocking work, and this task is what recognition
    // waits on. `Task.detached` puts it on the cooperative pool, where a
    // blocked thread is lost rather than yielded. The same defect was fixed
    // three times already: audio teardown, `fsync`, and the decode. This is the
    // fourth site and the one directly between the key release and the engine.
    let readable = Task.detached(priority: .utility) {
        await drain.value
        if let failure = disk.recordedFailure {
            abandonRecordingWriter(writer, managedWriter: managedWriter)
            throw failure
        }
        guard await RecordingGate.writing.enter() else {
            abandonRecordingWriter(writer, managedWriter: managedWriter)
            throw AudioCaptureError.writeFailed("another audio disk write is still in progress")
        }
        defer { RecordingGate.writing.leave() }
        do {
            // Left on this task deliberately. Moving it to the disk queue
            // deadlocked the capture tests: the seal runs while the disk write
            // gate is held, and the queue it would hop to is the same one the
            // pending durability work uses. The measurement in this release is
            // what says whether this actually costs anything; moving it on
            // suspicion is what caused a day of failed builds.
            return try writer.sealForReading()
        } catch {
            // `WAVWriter` releases its FileHandle on a seal fault, but the
            // production lifecycle reservation is separate ownership. Hand it
            // through the exact-once bounded abandon path or two header faults
            // would permanently force every later take into memory-only mode.
            abandonRecordingWriter(writer, managedWriter: managedWriter)
            throw error
        }
    }
    let durable = Task.detached(priority: .utility) {
        let finishedURL = try await readable.value
        // A short wait: this take holds one of two files until then, and nobody's words need it.
        guard await RecordingGate.settling.enter(within: .milliseconds(250)) else {
            // The final header is already readable. Close promptly, retain the
            // recovery file, and report that physical durability was not
            // proven instead of starting an unbounded fsync backlog.
            abandonRecordingWriter(writer, managedWriter: managedWriter)
            throw AudioCaptureError.writeFailed("recording durability is busy")
        }
        defer { RecordingGate.settling.leave() }
        // `fsync` waits on the disk; it does that on a thread of its own.
        try await onRecordingDisk {
            if let managedWriter {
                try managedWriter.synchronizeAndClose()
            } else {
                try writer.synchronizeAndClose()
            }
        }
        return finishedURL
    }
    let recovery = frozen.samples.map {
        MemoryRecoveryWAV(
            originalURL: url,
            samples: $0,
            sampleRate: Int(sampleRate),
            disposition: disposition
        )
    }
    let materializeRecovery: (@Sendable () async throws -> URL)?
    if let recovery {
        materializeRecovery = { try await recovery.materialize() }
    } else {
        materializeRecovery = nil
    }

    return CapturedRecording(
        url: url,
        duration: Double(frozen.totalSamples) / sampleRate,
        samples: frozen.samples,
        startupLatency: startupLatency,
        lostAudio: lostAudio,
        microphone: microphone,
        disposition: disposition,
        readableTask: readable,
        durableTask: durable,
        materializeRecovery: materializeRecovery,
        consumedSampleCount: consumedSampleCount
    )
}

/// A filesystem open is never a prerequisite for local dictation. When the
/// one-flight writer slot is busy or loses the race to the first PCM frame,
/// recognition receives the complete bounded samples immediately. A WAV is
/// materialized lazily only if failure recovery actually needs one.
func finalizeMemoryOnlyCapturedRecording(
    url: URL,
    frozen: FrozenPCM,
    sampleRate: Double,
    startupLatency: Duration? = nil,
    lostAudio: Duration? = nil,
    microphone: TakeMicrophone? = nil,
    disposition: RecordingDisposition = RecordingDisposition(),
    consumedSampleCount: Int = 0
) -> CapturedRecording {
    let unavailable = Task.detached(priority: .utility) { () throws -> URL in
        throw AudioCaptureError.writeFailed("the opportunistic recording file is unavailable")
    }
    let recovery = frozen.samples.map {
        MemoryRecoveryWAV(
            originalURL: url,
            samples: $0,
            sampleRate: Int(sampleRate),
            disposition: disposition
        )
    }
    let materializeRecovery: (@Sendable () async throws -> URL)?
    if let recovery {
        materializeRecovery = { try await recovery.materialize() }
    } else {
        materializeRecovery = nil
    }
    return CapturedRecording(
        url: url,
        duration: Double(frozen.totalSamples) / sampleRate,
        samples: frozen.samples,
        startupLatency: startupLatency,
        lostAudio: lostAudio,
        microphone: microphone,
        disposition: disposition,
        readableTask: unavailable,
        durableTask: unavailable,
        materializeRecovery: materializeRecovery,
        consumedSampleCount: consumedSampleCount
    )
}

private func finalizeRecordingContext(
    _ context: RecordingContext,
    pipeline: RecordingDiskPipeline?,
    frozen: FrozenPCM,
    sampleRate: Double
) -> CapturedRecording {
    let startupLatency = frozen.firstFrameAt.map {
        context.startedAt.duration(to: $0)
    }
    // The lease still holds the microphone metadata this take opened, even if
    // frozen mid-reopen.
    let microphone = context.shutdownLease.microphoneMetadata
    // The barrier. Past this line every frame the segmenter was given has been
    // processed, so the count is exact: the tail begins where the last segment
    // ended, with no frame recognized twice and none lost between them.
    let consumedSampleCount = context.segmentAttachment.drainConsumedSampleCount()
    if let pipeline {
        return finalizeCapturedRecording(
            url: context.url,
            writer: pipeline.writer,
            managedWriter: pipeline.managedWriter,
            disk: pipeline.disk,
            sink: pipeline.sink,
            frozen: frozen,
            sampleRate: sampleRate,
            startupLatency: startupLatency,
            lostAudio: context.continuity.lost,
            microphone: microphone,
            disposition: context.disposition,
            consumedSampleCount: consumedSampleCount
        )
    }
    return finalizeMemoryOnlyCapturedRecording(
        url: context.url,
        frozen: frozen,
        sampleRate: sampleRate,
        startupLatency: startupLatency,
        lostAudio: context.continuity.lost,
        microphone: microphone,
        disposition: context.disposition,
        consumedSampleCount: consumedSampleCount
    )
}

private func preserveTechnicalRecording(_ recording: CapturedRecording) async {
    do {
        _ = try await recording.readableURL()
        _ = try? await recording.durableURL()
    } catch {
        // A failed/absent raw pipeline still has the bounded valid PCM prefix.
        // Materialization is atomic, single-flight, disposition-aware, and
        // globally storage-gated.
        _ = try? await recording.materializedRecoveryURL()
    }
}

/// Technical capture failures own at most two recovery leases. Serialize their
/// storage work as one active plus one pending job so simultaneous memory-only
/// containments do not race the process-wide WAV write gate and discard one
/// otherwise complete prefix.
final class RecordingTechnicalPreservationContainment: @unchecked Sendable {
    typealias Operation = @Sendable () async -> Void

    private struct Job: Sendable {
        let id = UUID()
        let operation: Operation
        let releaseCapacity: @Sendable () -> Void
    }

    static let shared = RecordingTechnicalPreservationContainment()

    private let lock = NSLock()
    private var active: Job?
    private var pending: Job?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    func submit(
        _ operation: @escaping Operation,
        releaseCapacity: @escaping @Sendable () -> Void = {}
    ) {
        let job = Job(operation: operation, releaseCapacity: releaseCapacity)
        let shouldLaunch: Bool = lock.withLock {
            if active == nil {
                active = job
                return true
            }
            precondition(pending == nil, "technical recovery lease bound exceeded")
            pending = job
            return false
        }
        if shouldLaunch { launch(job) }
    }

    private func launch(_ job: Job) {
        Task.detached(priority: .utility) { [self] in
            await job.operation()
            finished(job)
        }
    }

    private func finished(_ job: Job) {
        let result: (Job?, [CheckedContinuation<Void, Never>]) = lock.withLock {
            guard active?.id == job.id else { return (nil, []) }
            if let next = pending {
                active = next
                pending = nil
                // Publish the free recovery lease only after this lane has a
                // slot for the newly admitted generation. Otherwise N+2 can
                // reserve in the tiny operation→finished gap and hit a full
                // active+pending queue.
                job.releaseCapacity()
                return (next, [])
            }
            active = nil
            job.releaseCapacity()
            let waiters = idleWaiters
            idleWaiters.removeAll(keepingCapacity: false)
            return (nil, waiters)
        }
        if let next = result.0 { launch(next) }
        for waiter in result.1 { waiter.resume() }
    }

    func waitUntilIdle() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if active == nil, pending == nil {
                lock.unlock()
                continuation.resume()
            } else {
                idleWaiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

func scheduleTechnicalRecordingPreservation(
    _ recording: CapturedRecording,
    lease: RecordingFreezeRecoveryLease,
    containment: RecordingTechnicalPreservationContainment = .shared,
    storageDeadline: Duration = .milliseconds(500)
) {
    containment.submit({
        // The deadline frees capacity. Quit still follows the actual writer.
        lease.pending.enter()
        let writer = Task {
            defer { lease.pending.leave() }
            await preserveTechnicalRecording(recording)
        }
        do {
            try await withTranscriptionDeadline(storageDeadline) {
                await writer.value
            }
        } catch {
            // The underlying descriptor/write lanes are independently bounded.
            // This deadline owns only the recovery lease and availability of
            // future captures; a cancellation-deaf syscall may finish later.
        }
    }, releaseCapacity: {
        lease.release()
    })
}

private func drainRingWithGrace(
    _ drain: AsyncStream<Void>?,
    grace: Duration = .milliseconds(50)
) async {
    guard let drain else { return }
    let drainTask = Task {
        for await _ in drain {}
    }
    let timer = Task {
        try? await Task.sleep(for: grace)
        drainTask.cancel()
    }
    await drainTask.value
    timer.cancel()
}

private func scheduleCancelledFreezePreservation(
    context: RecordingContext,
    drain: AsyncStream<Void>? = nil,
    prefrozen: FrozenPCM,
    sampleRate: Double
) {
    Task.detached(priority: .utility) {
        if let drain, context.disposition.state != .deleteRequested {
            await drainRingWithGrace(drain)
        }
        context.pcm.closeAdmission()
        await context.pcm.waitForCallbacksOrGrace()
        if context.disposition.state != .deleteRequested {
            await context.flushLiveThreeMicForRecovery()
        } else {
            context.abortLiveThreeMic()
        }
        let frozen = await context.pcm.recoverAfterCancelledFreeze(
            prefrozen: prefrozen,
            callbackGrace: .zero
        ) {
            context.disposition.state != .deleteRequested
        }
        let pipeline = context.diskAttachment.takePipeline()
        guard context.disposition.state != .deleteRequested else {
            if let pipeline {
                pipeline.sink.cancel()
                abandonRecordingWriter(
                    pipeline.writer,
                    managedWriter: pipeline.managedWriter,
                    deleteURL: context.url
                )
            }
            context.freezeRecoveryLease.release()
            return
        }
        let recording = finalizeRecordingContext(
            context,
            pipeline: pipeline,
            frozen: frozen,
            sampleRate: sampleRate
        )
        scheduleTechnicalRecordingPreservation(
            recording,
            lease: context.freezeRecoveryLease
        )
    }
}

/// Record from a microphone to a file.
///
/// The microphone opens at the moment the key is pressed and turns off immediately after recording:
/// the promise “the recording indicator is off while we are not listening” depends on this.
/// The price for this is a delay in the cold start, so the start does nothing but open the
/// device: a HAL I/O proc delivers its first sample ~48 ms after the key-down, where an
/// AVAudioEngine graph took ~130-170 ms. Bluetooth input still goes through the engine.
/// The built-in microphone then spends ~180 ms more on near silence before the room is
/// audible, whatever opened it; that part only a microphone left open could hide.
public actor MicrophoneCapture: AudioCapturing {
    public typealias ConverterFactory = @Sendable (AVAudioFormat, AVAudioFormat) -> AVAudioConverter?
    private let logger = Logger(subsystem: "is.waiwai.dictation", category: "capture")

    /// Where to put the records.
    private let directory: URL
    private let sampleRate: Double = 16_000
    private nonisolated let pendingPreservation = DispatchGroup()
    public nonisolated var hasPendingPreservation: Bool {
        pendingPreservation.wait(timeout: .now()) == .timedOut
    }

    private var microphone: (any CaptureInput)?
    private var activeContext: RecordingContext?
    /// A generation whose synchronous Core Audio open/start is executing on the
    /// bounded external lane. The actor owns only its logical token/context,
    /// so contain/abort and N+1 admission remain runnable during a native wedge.
    private var pendingStart: RecordingPendingStart?
    private var sessionTombstones = RecordingSessionTombstones()
    /// Compatibility storage for callers using the old two-call
    /// `stopRecording()` / `takeBufferedSamples()` API. Production receives
    /// PCM atomically in `CapturedRecording` and never touches this slot.
    private var legacyBufferedSamples: [Float]?

    /// Exact key/start-call acceptance → first committed 16 kHz frame SLO.
    /// This includes opening the microphone and its format setup, but never waits for the
    /// opportunistic disk writer. The snapshot is copied into the recording.
    private var timingSessionID: UUID?
    private var firstBufferAt: ContinuousClock.Instant?
    private var firstBufferHostSeconds: Double?
    private var startedAt: ContinuousClock.Instant?

    /// Waiting for the first frame - `waitForFirstFrame()` answers them.
    ///
    /// Everyone awakens exactly once: either by an incoming frame or by the end
    /// records. There is no second source of awakening on purpose - forgotten here
    /// the continuation would freeze the start of the dictation.
    private var firstFrameWaiters: [CheckedContinuation<Bool, Never>] = []
    /// Per-session first-frame timestamps and waiters so camera clock anchoring
    /// for take B can never read take A's stale timestamp or miss before start.
    private var latestAdmittedSession: DictationSessionID?
    private var firstFrameBySession: [(session: DictationSessionID, hostSeconds: Double)] = []
    private var endedWithoutFirstFrame: [DictationSessionID] = []
    private var sessionFirstFrameWaiters: [DictationSessionID: [CheckedContinuation<FirstFrameArrival, Never>]] = [:]

    /// The microphone of the current take hears the room (`MicrophoneWake`).
    private var isAwake = false
    /// `waitUntilAwake()`, answered like the first frame: by the microphone or
    /// by the end of the recording.
    private var awakeWaiters: [CheckedContinuation<Bool, Never>] = []

    /// The recording broke right during the speech.
    ///
    /// You can’t remain silent until it stops: the disk space has run out, otherwise
    /// will be discovered after five minutes of speaking - and there will be no more text.
    private let failureObserver: CoalescingCaptureFailureObserver
    /// Graceful capacity notification for a memory-only take. This is distinct
    /// from a user stop/interrupt: the controller freezes and transcribes the
    /// complete retained prefix under its normal stop SLO.
    private let memoryLimitObserver: CoalescingCaptureLimitObserver
    /// Best-effort samples listener for disposable UI metering only.
    ///
    /// Frames are 16 kHz mono but may be coalesced or dropped under load and do
    /// not carry a session identity. Streaming ASR, VAD, persistence, and any
    /// content-sensitive consumer must use a separate lossless/session-scoped
    /// path. The only production call site reduces these samples to a waveform
    /// peak; recognition uses `CapturedRecording.samples` instead.
    private let sampleObserver: CoalescingSampleObserver
    private final class WeakSegmentAttachment: @unchecked Sendable {
        let session: DictationSessionID
        weak var value: RecordingSegmentAttachment?
        init(session: DictationSessionID, value: RecordingSegmentAttachment) {
            self.session = session
            self.value = value
        }
    }

    /// Only the controls follow the newest take. Callbacks and recovery keep their own gate.
    private let currentPauseGate = OSAllocatedUnfairLock<CapturePauseGate?>(initialState: nil)
    private let currentSegmentAttachment = OSAllocatedUnfairLock<WeakSegmentAttachment?>(initialState: nil)
    /// Where finished pieces of a running take go, when anybody wants them.
    ///
    /// Absent by default, and absent is the old behaviour exactly: nothing is
    /// segmented, nothing is decoded early, and the take is recognized whole.
    /// A capture that is never given a sink does not even compute a peak.
    private var segmentSink: (@Sendable ([Float]) -> Void)?
    private var liveSegmentSink: (@Sendable (LiveSegmentEvent) -> Void)?
    private var liveAudioSink: (@Sendable ([Float]) -> Void)?
    private var liveLooks: LiveLooks.Parameters?
    private var endsUnbrokenSpeech = false
    private var streamsUnbrokenSpeech = false
    private let converterFactory: ConverterFactory

    /// Which microphone to record through, or `nil` for whatever the system
    /// calls default. Asked at every take, on the start lane, just before the
    /// microphone opens: one chosen, plugged in or pulled out since the last
    /// take is the one this take hears through.
    private let preferredInputDevice: @Sendable () -> AudioDeviceID?
    /// Opens the microphone for one take, at the key-down and never earlier.
    private let openInput: CaptureInputOpener
    private let calledOff = CalledOffStarts()
    /// Goes through the finished takes one after the other (`noteWhoWasAimedAt`).
    private var learning: Task<Void, Never>?
    private static let longestWaitToLearn: Duration = .seconds(60)
    /// Optional live microphone feed published by an active `MeetingCapture`.
    /// Reused on normal starts so dictation never contends with a background
    /// recording on Bluetooth/Core Audio, and bypassed on stall recovery.
    private let sharedMicrophoneFeed: SharedMicrophoneFeed?
    /// Optional hidden three-microphone spatial beamformer provider. When `nil`
    /// or `isEnabled() == false`, capture runs its unmodified single-channel
    /// path without any extra device or engine calls.
    private let threeMicProvider: (any ThreeMicCaptureProvider)?
    /// Internal opener seam for testing raw three-channel capture without
    /// touching real microphone hardware.
    private let openThreeMicInput: (@Sendable (AudioDeviceID?, Bool, Bool) -> (any CaptureInput)?)?
    private let streamHealthThresholds: CaptureStreamHealth.Thresholds
    private let streamHealthPollInterval: Duration
    private let reopenSchedule: CaptureReopenSchedule
    private static let reopenQueue = DispatchQueue(
        label: "is.waiwai.dictation.audio-reopen",
        qos: .userInitiated
    )
    private static let maxFormatReconfigurationsPerTake = 4
    /// With the three microphones a change of device may come while the last one
    /// is still being answered.
    private static let threeMicReopenQueue = DispatchQueue(
        label: "is.waiwai.dictation.audio-reopen.three",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let maxThreeMicReconfigurationsPerTake = 6

    public init(
        directory: URL,
        onFailure: @escaping @Sendable (DictationSessionID, AudioCaptureError) -> Void = { _, _ in },
        onSamples: @escaping @Sendable ([Float]) -> Void = { _ in },
        onMemoryLimitReached: @escaping @Sendable (DictationSessionID) -> Void = { _ in },
        converterFactory: @escaping ConverterFactory = { AVAudioConverter(from: $0, to: $1) },
        preferredInputDevice: @escaping @Sendable () -> AudioDeviceID? = { nil },
        sharedMicrophoneFeed: SharedMicrophoneFeed? = nil,
        threeMicProvider: (any ThreeMicCaptureProvider)? = nil
    ) {
        self.init(
            directory: directory,
            onFailure: onFailure,
            onSamples: onSamples,
            onMemoryLimitReached: onMemoryLimitReached,
            converterFactory: converterFactory,
            preferredInputDevice: preferredInputDevice,
            openInput: CaptureInputs.open,
            sharedMicrophoneFeed: sharedMicrophoneFeed,
            threeMicProvider: threeMicProvider
        )
    }

    init(
        directory: URL,
        onFailure: @escaping @Sendable (DictationSessionID, AudioCaptureError) -> Void = { _, _ in },
        onSamples: @escaping @Sendable ([Float]) -> Void = { _ in },
        onMemoryLimitReached: @escaping @Sendable (DictationSessionID) -> Void = { _ in },
        converterFactory: @escaping ConverterFactory = { AVAudioConverter(from: $0, to: $1) },
        preferredInputDevice: @escaping @Sendable () -> AudioDeviceID? = { nil },
        openInput: @escaping CaptureInputOpener,
        sharedMicrophoneFeed: SharedMicrophoneFeed? = nil,
        threeMicProvider: (any ThreeMicCaptureProvider)? = nil,
        openThreeMicInput: (@Sendable (AudioDeviceID?, Bool, Bool) -> (any CaptureInput)?)? = nil,
        streamHealthThresholds: CaptureStreamHealth.Thresholds = .standard,
        streamHealthPollInterval: Duration = .milliseconds(500),
        reopenSchedule: CaptureReopenSchedule = .standard
    ) {
        self.openInput = openInput
        self.sharedMicrophoneFeed = sharedMicrophoneFeed
        self.threeMicProvider = threeMicProvider
        self.openThreeMicInput = openThreeMicInput
        self.preferredInputDevice = preferredInputDevice
        self.directory = directory
        failureObserver = CoalescingCaptureFailureObserver(consume: onFailure)
        memoryLimitObserver = CoalescingCaptureLimitObserver(consume: onMemoryLimitReached)
        sampleObserver = CoalescingSampleObserver(consume: onSamples)
        self.converterFactory = converterFactory
        self.streamHealthThresholds = streamHealthThresholds
        self.streamHealthPollInterval = streamHealthPollInterval
        self.reopenSchedule = reopenSchedule
    }

    /// How long from actor acceptance of `startRecording` to the first
    /// nonempty 16 kHz frame committed to the lossless PCM session.
    ///
    /// `stopRecording` does not reset these marks; only a newer accepted start
    /// does, so reading after stopping is legal.
    public func startupLatency() async -> Duration? {
        guard let startedAt, let firstBufferAt else { return nil }
        return startedAt.duration(to: firstBufferAt)
    }

    /// The first frame has already arrived - or it won’t happen.
    ///
    /// It's safe to wait: the continuation is registered and the actor is released, so
    /// stopping and interrupting the recording goes through and wakes up those waiting.
    public func waitForFirstFrame() async -> Bool {
        if firstBufferAt != nil { return true }
        guard microphone != nil || pendingStart != nil else { return false }
        return await withCheckedContinuation { continuation in
            firstFrameWaiters.append(continuation)
        }
    }

    public func firstFrameHostTimeSeconds() async -> Double? {
        if let firstBufferHostSeconds { return firstBufferHostSeconds }
        if let firstBufferAt { return LipMonotonicClock.seconds(for: firstBufferAt) }
        return nil
    }

    public func firstFrame(for session: DictationSessionID) async -> FirstFrameArrival {
        if let recorded = firstFrameBySession.first(where: { $0.session == session }) {
            return .arrived(hostTimeSeconds: recorded.hostSeconds)
        }
        if endedWithoutFirstFrame.contains(session)
            || sessionTombstones.contains(session)
            || latestAdmittedSession.map({ session < $0 }) == true {
            return .ended
        }
        return await withCheckedContinuation { continuation in
            sessionFirstFrameWaiters[session, default: []].append(continuation)
        }
    }

    private func recordSessionFirstFrame(_ session: DictationSessionID, hostSeconds: Double) {
        if !firstFrameBySession.contains(where: { $0.session == session }) {
            firstFrameBySession.append((session: session, hostSeconds: hostSeconds))
            if firstFrameBySession.count > 8 { firstFrameBySession.removeFirst() }
        }
        if let waiters = sessionFirstFrameWaiters.removeValue(forKey: session) {
            for waiter in waiters { waiter.resume(returning: .arrived(hostTimeSeconds: hostSeconds)) }
        }
    }

    private func endSessionFirstFrameWaiters(for session: DictationSessionID) {
        if !firstFrameBySession.contains(where: { $0.session == session }),
           !endedWithoutFirstFrame.contains(session) {
            endedWithoutFirstFrame.append(session)
            if endedWithoutFirstFrame.count > 16 { endedWithoutFirstFrame.removeFirst() }
        }
        if let waiters = sessionFirstFrameWaiters.removeValue(forKey: session) {
            for waiter in waiters { waiter.resume(returning: .ended) }
        }
    }

    private func endSessionFirstFrameWaiters(olderThan session: DictationSessionID) {
        let older = sessionFirstFrameWaiters.keys.filter { $0 < session }
        for stale in older { endSessionFirstFrameWaiters(for: stale) }
    }

    public func waitUntilAwake() async -> Bool {
        if isAwake { return true }
        guard microphone != nil || pendingStart != nil else { return false }
        return await withCheckedContinuation { continuation in
            awakeWaiters.append(continuation)
        }
    }

    private func answerAwakeWaiters(_ awake: Bool) {
        let waiting = awakeWaiters
        awakeWaiters = []
        for waiter in waiting { waiter.resume(returning: awake) }
    }

    private func wakeFirstFrameWaiters(arrived: Bool) {
        // Without a frame it is the recording that ended, for everybody.
        if !arrived { answerAwakeWaiters(false) }
        guard !firstFrameWaiters.isEmpty else { return }
        let waiting = firstFrameWaiters
        firstFrameWaiters = []
        for waiter in waiting { waiter.resume(returning: arrived) }
    }

    public nonisolated func setPaused(_ paused: Bool) -> Bool {
        guard let gate = currentPauseGate.withLock({ $0 }) else { return false }
        gate.setPaused(paused)
        return true
    }

    public nonisolated var recordedSampleCount: Int {
        currentPauseGate.withLock { $0 }?.committedSampleCount ?? 0
    }

    /// 0.4 s of silence where a pause begins, then nothing until it ends.
    public nonisolated var pauseSeamSamples: Int { 6_400 }

    /// Ask for finished segments as the recording runs.
    ///
    /// Set before `startRecording` to cover the whole take; setting it during
    /// one takes effect from the next committed frame. Passing `nil` stops
    /// segmentation, and the take falls back to being recognized whole.
    public func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) {
        segmentSink = sink
        activeContext?.segmentAttachment.setSink(sink)
    }

    public func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) {
        liveSegmentSink = sink
        activeContext?.segmentAttachment.setLiveSink(sink)
    }

    public func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) {
        liveAudioSink = sink
        activeContext?.liveAudioAttachment.setSink(sink)
    }

    public func setLiveLooks(_ looks: LiveLooks.Parameters?) {
        liveLooks = looks
    }

    public nonisolated func setLiveLooks(_ looks: LiveLooks.Parameters?, for session: DictationSessionID) {
        let attachment = currentSegmentAttachment.withLock { current -> RecordingSegmentAttachment? in
            guard let current, current.session == session else { return nil }
            return current.value
        }
        attachment?.setLiveLooks(looks)
    }

    public func setEndsUnbrokenSpeech(_ ends: Bool) { endsUnbrokenSpeech = ends }

    public func setStreamsUnbrokenSpeech(_ enabled: Bool) { streamsUnbrokenSpeech = enabled }

    public func startRecording() async throws -> URL {
        try await startActiveRecording(
            session: DictationSessionID(),
            disposition: RecordingDisposition()
        )
    }

    /// The controller owns this monotonic identity before it asks AVFAudio to
    /// start. It therefore fences cancellation even while `startRecording`
    /// has not returned a URL yet.
    public func startRecording(session: DictationSessionID) async throws -> URL {
        try await startActiveRecording(
            session: session,
            disposition: RecordingDisposition()
        )
    }

    public func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition
    ) async throws -> URL {
        try await startActiveRecording(
            session: session,
            disposition: disposition,
            callbacks: nil
        )
    }

    public func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        callbacks: CaptureCallbacks
    ) async throws -> URL {
        try await startActiveRecording(
            session: session,
            disposition: disposition,
            callbacks: callbacks
        )
    }

    private func startActiveRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        callbacks: CaptureCallbacks? = nil
    ) async throws -> URL {
        var didAdmitStart = false
        defer {
            if !didAdmitStart { endSessionFirstFrameWaiters(for: session) }
        }
        guard !sessionTombstones.contains(session),
              disposition.state == .active else {
            throw CancellationError()
        }
        if microphone != nil || activeContext != nil || pendingStart != nil {
            guard detachSupersededRecordingForAdmission(requestedSession: session) else {
                throw AudioCaptureError.engineUnavailable("recording is already in progress")
            }
        }
        guard microphone == nil, activeContext == nil, pendingStart == nil else {
            throw AudioCaptureError.engineUnavailable("recording is already in progress")
        }
        guard let startReservation = RecordingEngineStartContainment.shared.reserve() else {
            throw AudioCaptureError.engineUnavailable(
                "previous microphone starts are still in progress"
            )
        }
        var startWasSubmitted = false
        defer {
            if !startWasSubmitted {
                RecordingEngineStartContainment.shared.release(startReservation)
            }
        }

        // Those waiting for the last entry (if there are any left) will no longer wait for it
        // frame: their recording has ended.
        wakeFirstFrameWaiters(arrived: false)
        if latestAdmittedSession.map({ session > $0 }) ?? true {
            latestAdmittedSession = session
        }
        endSessionFirstFrameWaiters(olderThan: session)
        timingSessionID = nil
        let acceptedAt = ContinuousClock.now
        startedAt = acceptedAt
        firstBufferAt = nil
        firstBufferHostSeconds = nil
        isAwake = false
        legacyBufferedSamples = nil

        let url = directory.appending(
            path: "take-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).wav",
            directoryHint: .notDirectory
        )
        disposition.register([url])

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioCaptureError.engineUnavailable("couldn't create the recording format")
        }

        guard let shutdownReservation = RecordingEngineShutdownContainment.shared.reserve() else {
            throw AudioCaptureError.engineUnavailable(
                "previous microphone shutdowns are still in progress"
            )
        }
        guard let freezeRecoveryReservation = RecordingFreezeRecoveryContainment.shared.reserve()
        else {
            RecordingEngineShutdownContainment.shared.release(shutdownReservation)
            throw AudioCaptureError.engineUnavailable(
                "previous recording recovery callbacks are still in progress"
            )
        }
        let freezeRecoveryLease = RecordingFreezeRecoveryLease(
            reservation: freezeRecoveryReservation, pending: pendingPreservation
        )
        let shutdownLease = RecordingEngineShutdownLease(reservation: shutdownReservation)

        let sessionID = UUID()
        let pcm = RecordingPCMBuffer(maximumSamples: 5 * 60 * Int(sampleRate))
        let conversionSequencer = RecordingTapConversionSequencer()
        let captureFailure = RecordingCaptureFailureLedger()
        let diskAttachment = RecordingDiskAttachment {
            RecordingWriterOpenCoordinator.shared.cancel(session: session)
        }
        // One per take: a new recording starts from silence, having heard
        // nobody, so it must not inherit the previous take's pending audio.
        // When callbacks are supplied at admission, bind them immutably to
        // this session so a later take can never rebind this attachment.
        let segmentAttachment: RecordingSegmentAttachment
        let liveAudioAttachment: LiveAudioAttachment
        if let callbacks {
            let boundSegmentSink = callbacks.liveSegmentSink.map { sink in
                { @Sendable (event: LiveSegmentEvent) in sink(session, event) }
            }
            let boundAudioSink = callbacks.liveAudioSink.map { sink in
                { @Sendable (samples: [Float]) in sink(session, samples) }
            }
            segmentAttachment = RecordingSegmentAttachment(
                looks: callbacks.liveLooks,
                endsUnbrokenSpeech: callbacks.endsUnbrokenSpeech,
                streamsUnbrokenSpeech: callbacks.streamsUnbrokenSpeech,
                streamsFrom: callbacks.streamsFrom,
                session: session,
                liveSink: boundSegmentSink,
                boundAtInit: true
            )
            liveAudioAttachment = LiveAudioAttachment(sink: boundAudioSink, boundAtInit: true)
        } else {
            segmentAttachment = RecordingSegmentAttachment(
                looks: liveLooks,
                endsUnbrokenSpeech: endsUnbrokenSpeech,
                streamsUnbrokenSpeech: streamsUnbrokenSpeech
            )
            segmentAttachment.setSink(segmentSink)
            segmentAttachment.setLiveSink(liveSegmentSink)
            liveAudioAttachment = LiveAudioAttachment(sink: liveAudioSink)
        }
        let continuity = DeviceContinuity()
        let streamHealth = RecordingStreamHealthMonitor(thresholds: streamHealthThresholds)
        let fallbackSeam = RecordingFallbackSeam()
        let seamClock = RecordingSeamClock()
        let wantsThreeMicJoin = threeMicProvider?.isEnabled() == true
        let wantsWhisperOwnerRaw = threeMicProvider?.isWhisperOwnerEnabled() == true
        let activeThreeMicProvider: (any ThreeMicCaptureProvider)? =
            (wantsThreeMicJoin || wantsWhisperOwnerRaw) ? threeMicProvider : nil
        // A take that begins on another microphone than the MacBook's own is an ordinary one,
        // whatever was wanted when the key went down.
        let isThreeMicTake = OSAllocatedUnfairLock(initialState: activeThreeMicProvider != nil)
        let sampleObserver = sampleObserver
        sampleObserver.reset()
        let pauseGate = CapturePauseGate(seamSamples: pauseSeamSamples)
        currentPauseGate.withLock { $0 = pauseGate }
        currentSegmentAttachment.withLock { $0 = WeakSegmentAttachment(session: session, value: segmentAttachment) }
        let commitConverted: @Sendable (
            _ heard: [Float],
            _ frame: RecordingPCMFrame,
            _ observedAt: ContinuousClock.Instant,
            _ firstFrameAt: ContinuousClock.Instant,
            _ hostSeconds: Double?,
            _ rawHostSeconds: Double?,
            _ applyPauseGate: Bool,
            _ pauseStamp: CapturePauseStamp?,
            _ applyFallbackSeam: Bool,
            _ wake: InputWake?,
            _ observeHealth: Bool
        ) -> [Float] = { [weak self] heard, frame, observedAt, firstFrameAt, hostSeconds, rawHostSeconds, applyPauseGate, pauseStamp, applyFallbackSeam, wake, observeHealth in
            guard !heard.isEmpty else { return heard }
            if observeHealth {
                streamHealth.observe(samples: heard, at: observedAt)
            }
            if let wake, wake.hear(heard) {
                Task { [weak self] in await self?.markAwake(sessionID: sessionID) }
            }
            var samples = applyPauseGate
                ? pauseGate.admit(heard, sampleRate: 16_000, bufferStartHostSeconds: rawHostSeconds, at: pauseStamp)
                : heard
            guard !samples.isEmpty else { return samples }
            if applyFallbackSeam {
                fallbackSeam.smooth(&samples)
            }
            let append = diskAttachment.append(
                samples,
                frame: frame,
                at: firstFrameAt,
                to: pcm
            )
            guard !append.wasRejected else {
                // Cancelled-freeze recovery already sealed this old
                // generation. The late converter result must not reach
                // its WAV, metering, or first-frame observer.
                return []
            }
            if append.isFirstFrame {
                Task { [weak self] in
                    await self?.markFirstFrame(
                        sessionID: sessionID,
                        at: firstFrameAt,
                        hostSeconds: hostSeconds
                    )
                }
            }
            let committed = append.committedSamples ?? []
            if !committed.isEmpty {
                // The same committed frames, to the thing that decides where
                // this take can be cut. Inside the sequenced turn because
                // order is the whole contract: a segmenter fed out of order
                // would place seams in the wrong places.
                segmentAttachment.submit(committed)
                liveAudioAttachment.submit(committed)
            }
            if append.didReachHardLimit {
                // Preserve the complete bounded prefix and prevent
                // already-overlapped callbacks from committing behind
                // it. This is a graceful controller stop, never a fatal
                // ledger entry that would discard recognizer-ready PCM.
                conversionSequencer.cancelPending()
                diskAttachment.closeForMemoryLimit()
                Task { [weak self] in
                    await self?.reportMemoryLimitReached(
                        sessionID: sessionID,
                        url: url
                    )
                }
                return committed
            }
            // The turn covers the full lossless commit, not just the
            // stateful converter. Otherwise overlapped callbacks could
            // reorder the WAV after the five-minute PCM fallback.
            return committed
        }
        // The handler for whatever format the microphone turns out to have,
        // which only opening it can tell, and that happens on the start lane.
        let makeHandler: @Sendable (AVAudioConverter?, Bool, MicrophoneKind) -> StampedCaptureHandler = { [weak self] converter, raiseRawBuiltIn, kind in
            let input = pcm.installInput()
            let wake = InputWake(kind: kind)
            return { [weak self] buffer, when, pauseStamp in
                let sampleTime = when.isSampleTimeValid ? when.sampleTime : nil
                #if canImport(Darwin)
                let hasValidHost = when.isHostTimeValid && when.hostTime > 0
                let bufferHostSeconds: Double? = hasValidHost
                    ? LipMonotonicClock.seconds(forHostTime: when.hostTime)
                    : nil
                let bufferRawHostSeconds: Double? = hasValidHost
                    ? LipMonotonicClock.hostTimeSeconds(for: when.hostTime)
                    : nil
                #else
                let bufferHostSeconds: Double? = nil
                let bufferRawHostSeconds: Double? = nil
                #endif
                guard let frame = pcm.beginFrame(sampleTime: sampleTime, input: input) else { return }
                defer { pcm.endFrame() }
                continuity.observe(sampleTime: sampleTime, frames: buffer.frameLength,
                                   sampleRate: buffer.format.sampleRate)
                continuity.hear(buffer, hostSeconds: bufferRawHostSeconds)

                do {
                    let samples = try conversionSequencer.perform(frame: frame) {
                        // The beginning of a three-mic take comes ready, see `hearBeginning`.
                        let isReady = Self.formatsMatch(buffer.format, targetFormat)
                        var heard = try Self.extractSamples(
                            from: buffer,
                            using: isReady ? nil : converter,
                            target: targetFormat
                        )
                        if raiseRawBuiltIn, !isReady {
                            for i in heard.indices { heard[i] = ThreeMicSettings.raised(heard[i]) }
                        }
                        let at = ContinuousClock.now
                        guard isThreeMicTake.withLock({ $0 }) else {
                            return commitConverted(
                                heard, frame, at, at, bufferHostSeconds, bufferRawHostSeconds, true, pauseStamp, true, wake, true
                            )
                        }
                        guard !heard.isEmpty else { return [] }
                        // Observe real device audio on stream health & wake before seam alignment
                        // so synthetic silence across a switch gap never triggers false stall recovery.
                        streamHealth.observe(samples: heard, at: at)
                        if wake.hear(heard) {
                            Task { [weak self] in await self?.markAwake(sessionID: sessionID) }
                        }
                        let alignment = seamClock.alignPostSeamBuffer(
                            startHostSeconds: bufferRawHostSeconds,
                            sampleCount16k: heard.count
                        )
                        if alignment.leadingSilenceSamples > 0 {
                            continuity.recordGap(.seconds(Double(alignment.leadingSilenceSamples) / 16_000.0))
                            let rawGap = [Float](repeating: 0, count: alignment.leadingSilenceSamples)
                            let admittedGap = pauseGate.admit(
                                rawGap,
                                sampleRate: 16_000,
                                bufferStartHostSeconds: alignment.silenceStartHostSeconds,
                                at: pauseStamp
                            )
                            var admittedSpeech = pauseGate.admit(
                                heard,
                                sampleRate: 16_000,
                                bufferStartHostSeconds: bufferRawHostSeconds,
                                at: pauseStamp
                            )
                            if !admittedGap.isEmpty {
                                fallbackSeam.arm(lastSample: 0)
                            }
                            fallbackSeam.smooth(&admittedSpeech)
                            let combined = admittedGap + admittedSpeech
                            guard !combined.isEmpty else { return [] }
                            return commitConverted(
                                combined, frame, at, at, bufferHostSeconds, nil, false, nil, false, nil, false
                            )
                        }
                        if alignment.trimLeadingSamples > 0 {
                            guard alignment.trimLeadingSamples < heard.count else { return [] }
                            let trimmed = Array(heard.dropFirst(alignment.trimLeadingSamples))
                            let trimmedHost = bufferRawHostSeconds.map {
                                $0 + Double(alignment.trimLeadingSamples) / 16_000.0
                            }
                            return commitConverted(
                                trimmed, frame, at, at, bufferHostSeconds, trimmedHost, true, pauseStamp, true, nil, false
                            )
                        }
                        return commitConverted(
                            heard, frame, at, at, bufferHostSeconds, bufferRawHostSeconds, true, pauseStamp, true, nil, false
                        )
                    }
                    guard !samples.isEmpty else { return }
                    // Metering is deliberately outside the ordered/lossless turn:
                    // it coalesces frames and cannot affect captured content.
                    sampleObserver.submit(samples)
                } catch is CancellationError {
                    // Normal for callbacks waiting behind a session that was
                    // cancelled. The old session owns no live failure UI anymore.
                } catch {
                    let failure = AudioCaptureError.unsupportedAudioFormat(
                        "audio conversion failed: \(error.localizedDescription)"
                    )
                    conversionSequencer.cancelPending()
                    if captureFailure.record(failure) {
                        Task { [weak self] in
                            await self?.reportLiveFailure(
                                failure,
                                sessionID: sessionID,
                                url: url
                            )
                        }
                    }
                }
            }
        }
        let converterFactory = converterFactory
        let makeLiveThreeMicHandler: @Sendable (RecordingLiveThreeMicState, RecordingRawThreeMicState?) -> StampedCaptureHandler = {
            [weak self] liveThreeMic, rawThreeMic in
            let input = pcm.installInput()
            let wake = InputWake(kind: .builtIn)
            let mismatchConverters = RecordingFallbackConverterCache()
            return { [weak self] buffer, when, pauseStamp in
                let sampleTime = when.isSampleTimeValid ? when.sampleTime : nil
                #if canImport(Darwin)
                let hasValidHost = when.isHostTimeValid && when.hostTime > 0
                let bufferHostSeconds: Double? = hasValidHost
                    ? LipMonotonicClock.seconds(forHostTime: when.hostTime)
                    : nil
                let bufferRawHostSeconds: Double? = hasValidHost
                    ? LipMonotonicClock.hostTimeSeconds(for: when.hostTime)
                    : nil
                #else
                let bufferHostSeconds: Double? = nil
                let bufferRawHostSeconds: Double? = nil
                #endif
                guard let frame = pcm.beginFrame(sampleTime: sampleTime, input: input) else { return }
                defer { pcm.endFrame() }
                continuity.observe(sampleTime: sampleTime, frames: buffer.frameLength,
                                   sampleRate: buffer.format.sampleRate)
                continuity.hear(buffer, hostSeconds: bufferRawHostSeconds)

                do {
                    let samples = try conversionSequencer.perform(frame: frame) { () throws -> [Float] in
                        let now = ContinuousClock.now
                        // Keep cold-start activation-tap pre-roll from key-down before
                        // the first HAL 3-ch cycle so the first word is never clipped.
                        let preRoll = liveThreeMic.takePreRollOnce(beforeHostSeconds: bufferRawHostSeconds)
                        var outputToCommit: [Float] = []
                        var preRollHostMono: Double?
                        if !preRoll.samples16k.isEmpty {
                            seamClock.recordDelivered(
                                startHostSeconds: preRoll.firstHostSeconds,
                                durationSeconds: Double(preRoll.samples16k.count) / 16_000.0
                            )
                            let admittedPreRoll = pauseGate.admit(
                                preRoll.samples16k,
                                sampleRate: 16_000,
                                bufferStartHostSeconds: preRoll.firstHostSeconds,
                                at: pauseStamp
                            )
                            if !admittedPreRoll.isEmpty {
                                streamHealth.observe(samples: admittedPreRoll, at: now)
                                if wake.hear(admittedPreRoll) {
                                    Task { [weak self] in await self?.markAwake(sessionID: sessionID) }
                                }
                                outputToCommit.append(contentsOf: admittedPreRoll)
                                liveThreeMic.noteBefore(admittedPreRoll.count)
                                fallbackSeam.arm(lastSample: admittedPreRoll.last)
                                #if canImport(Darwin)
                                if let preHost = preRoll.firstHostSeconds, preHost.isFinite {
                                    preRollHostMono = LipMonotonicClock.seconds(forHostClockSeconds: preHost)
                                } else if let bufferHostSeconds {
                                    // The camera indexes committed audio, including the mono
                                    // prefix. The first array frame follows that prefix.
                                    preRollHostMono = bufferHostSeconds - Double(admittedPreRoll.count) / 16_000.0
                                }
                                #endif
                            }
                        }

                        let arrival = liveThreeMic.noteRawArrival(
                            at: now,
                            hostSeconds: preRollHostMono ?? bufferHostSeconds
                        )
                        if arrival.isFirst {
                            Task { [weak self] in
                                await self?.markFirstFrame(
                                    sessionID: sessionID,
                                    at: arrival.at,
                                    hostSeconds: arrival.hostSeconds
                                )
                            }
                        }

                        seamClock.recordDelivered(
                            startHostSeconds: bufferRawHostSeconds,
                            durationSeconds: Double(buffer.frameLength) / max(1, buffer.format.sampleRate)
                        )
                        let slices = pauseGate.planSlices(
                            frameCount: Int(buffer.frameLength),
                            sampleRate: max(1, buffer.format.sampleRate),
                            bufferStartHostSeconds: bufferRawHostSeconds,
                            at: pauseStamp
                        )
                        if slices.isEmpty {
                            let probe = Self.extractHealthProbe(from: buffer)
                            if !probe.isEmpty { streamHealth.observe(samples: probe, at: now) }
                            guard !outputToCommit.isEmpty else { return [] }
                            let stamp = liveThreeMic.initialFrameStamp
                            return commitConverted(
                                outputToCommit, frame, now, stamp.at ?? now,
                                stamp.hostSeconds ?? bufferHostSeconds, nil, false, nil, false, nil, true
                            )
                        }

                        var joinedOrFallback: [Float] = []
                        for slice in slices {
                            let piece: AVAudioPCMBuffer?
                            let isSilentSlice: Bool
                            switch slice {
                            case let .speech(range):
                                piece = RecordingLiveThreeMicState.slice(buffer, range: range)
                                isSilentSlice = false
                                if let piece { rawThreeMic?.keep(piece, isPaused: false) }
                            case let .silence(samples16k):
                                rawThreeMic?.giveUp()
                                let probe = Self.extractHealthProbe(from: buffer)
                                if !probe.isEmpty { streamHealth.observe(samples: probe, at: now) }
                                piece = RecordingLiveThreeMicState.silence(like: buffer, samples: samples16k)
                                isSilentSlice = true
                            }
                            guard let piece else { continue }
                            let heardBefore = liveThreeMic.heardSamples
                            let result = liveThreeMic.process(piece, isPause: isSilentSlice)
                            pauseGate.commit(liveThreeMic.heardSamples - heardBefore)

                            // Wake the listening bar on the raw reference sound (80 ms)
                            // instead of waiting for joined STFT latency (~192 ms).
                            if !isSilentSlice {
                                let rawRef = liveThreeMic.lastRawReference16k
                                if !rawRef.isEmpty {
                                    streamHealth.observe(samples: rawRef, at: now)
                                    if wake.hear(rawRef) {
                                        Task { [weak self] in await self?.markAwake(sessionID: sessionID) }
                                    }
                                }
                            }

                            switch result {
                            case let .samples(joined):
                                if !joined.isEmpty {
                                    var smoothed = joined
                                    fallbackSeam.smooth(&smoothed)
                                    joinedOrFallback.append(contentsOf: smoothed)
                                } else {
                                    let probe = Self.extractHealthProbe(from: piece)
                                    if !probe.isEmpty { streamHealth.observe(samples: probe, at: now) }
                                }
                            case let .formatMismatchFallback(bridge, seamAnchor):
                                rawThreeMic?.giveUp()
                                if !bridge.isEmpty {
                                    var smoothedBridge = bridge
                                    fallbackSeam.smooth(&smoothedBridge)
                                    joinedOrFallback.append(contentsOf: smoothedBridge)
                                }
                                if let seamAnchor {
                                    fallbackSeam.arm(lastSample: seamAnchor)
                                }
                                if ThreeMicSettings.shouldRaiseRawBuiltInFallback(
                                    isFeatureEnabled: true,
                                    microphoneKind: .builtIn,
                                    channelCount: Int(piece.format.channelCount),
                                    sampleRate: piece.format.sampleRate
                                ) {
                                    RecordingThreeMicState.raise(piece)
                                }
                                let fallbackConverter = try mismatchConverters.converter(
                                    for: piece.format,
                                    target: targetFormat,
                                    factory: converterFactory
                                )
                                var converted = try Self.extractSamples(
                                    from: piece,
                                    using: fallbackConverter,
                                    target: targetFormat
                                )
                                if !converted.isEmpty {
                                    pauseGate.commit(converted.count)
                                    if !isSilentSlice, wake.hear(converted) {
                                        Task { [weak self] in await self?.markAwake(sessionID: sessionID) }
                                    }
                                    fallbackSeam.smooth(&converted)
                                    joinedOrFallback.append(contentsOf: converted)
                                }
                            }
                        }

                        outputToCommit.append(contentsOf: joinedOrFallback)
                        guard !outputToCommit.isEmpty else { return [] }
                        let stamp = liveThreeMic.initialFrameStamp
                        return commitConverted(
                            outputToCommit,
                            frame,
                            now,
                            stamp.at ?? now,
                            stamp.hostSeconds ?? bufferHostSeconds,
                            nil,
                            false,
                            nil,
                            false,
                            nil,
                            true
                        )
                    }
                    guard !samples.isEmpty else { return }
                    sampleObserver.submit(samples)
                } catch is CancellationError {
                    // Normal for callbacks waiting behind a session that was
                    // cancelled. The old session owns no live failure UI anymore.
                } catch {
                    let failure = AudioCaptureError.unsupportedAudioFormat(
                        "audio conversion failed: \(error.localizedDescription)"
                    )
                    conversionSequencer.cancelPending()
                    if captureFailure.record(failure) {
                        Task { [weak self] in
                            await self?.reportLiveFailure(
                                failure,
                                sessionID: sessionID,
                                url: url
                            )
                        }
                    }
                }
            }
        }
        // A microphone unplugged under a running take. Everything recorded
        // until now is sound and kept for Retry. One report per take.
        let deviceLost = OnceFlag()
        let onLost: @Sendable () -> Void = { [weak self] in
            guard deviceLost.claim() else { return }
            Task { [weak self] in
                await self?.reportMicrophoneLost(sessionID: sessionID, url: url)
            }
        }
        let initialFormatChanged = OnceFlag()
        let onInitialFormatChanged: @Sendable () -> Void = { [weak self] in
            guard initialFormatChanged.claim() else { return }
            Task { [weak self] in
                await self?.handleFormatChanged(sessionID: sessionID, url: url)
            }
        }
        let context = RecordingContext(
            id: sessionID,
            session: session,
            disposition: disposition,
            url: url,
            targetFormat: targetFormat,
            pcm: pcm,
            conversionSequencer: conversionSequencer,
            captureFailure: captureFailure,
            diskAttachment: diskAttachment,
            segmentAttachment: segmentAttachment,
            liveAudioAttachment: liveAudioAttachment,
            shutdownLease: shutdownLease,
            freezeRecoveryLease: freezeRecoveryLease,
            startedAt: acceptedAt,
            continuity: continuity,
            streamHealth: streamHealth,
            fallbackSeam: fallbackSeam,
            seamClock: seamClock,
            pauseGate: pauseGate,
            isThreeMicTake: isThreeMicTake,
            makeHandler: makeHandler,
            onLost: onLost
        )
        pendingStart = RecordingPendingStart(
            reservation: startReservation,
            context: context
        )
        didAdmitStart = true
        timingSessionID = context.id

        let reportDiskFailure: @Sendable (AudioCaptureError) -> Void = { [weak self] error in
            Task { [weak self] in
                await self?.reportLiveFailure(
                    error,
                    sessionID: sessionID,
                    url: url
                )
            }
        }
        let writer = WAVWriter(url: url, sampleRate: Int(sampleRate), channels: 1)
        let writerWasSubmitted = RecordingWriterOpenCoordinator.shared.begin(
            writer: writer,
            session: session,
            disposition: disposition
        ) { result in
            switch result {
            case let .opened(managedWriter):
                let disk = RecordingDiskState(
                    writer: managedWriter.writer,
                    onUnrecoverableFailure: reportDiskFailure
                )
                let sink = FrameSink()
                let enqueue = sink.start(
                    onOverflow: { disk.queueOverflowed() },
                    consume: { await disk.append($0) }
                )
                let pipeline = RecordingDiskPipeline(
                    managedWriter: managedWriter,
                    disk: disk,
                    sink: sink,
                    enqueue: enqueue
                )
                guard diskAttachment.attach(pipeline) else {
                    sink.cancel()
                    managedWriter.scheduleAbandon(deleteURL: url)
                    return
                }
            case .failed, .cancelled:
                diskAttachment.openFailed()
            }
        }
        if !writerWasSubmitted {
            diskAttachment.openFailed()
        }

        let sharedFeed = sharedMicrophoneFeed
        let directOpen = openInput
        let threeMicOpener = openThreeMicInput
        let resolvePreferred = preferredInputDevice
        let calledOff = calledOff
        let openWithShared: CaptureInputOpener = { device in
            if let shared = sharedFeed?.openSharedInput(for: device) {
                return shared
            }
            // With the switch off nothing here is asked, and `directOpen` is every take's way.
            if let provider = activeThreeMicProvider, threeMicOpener == nil || provider.wantsThreeMicrophones() {
                let opener = threeMicOpener ?? { preferred, enabled, hasShared in
                    ThreeMicCaptureInput.openIfEligible(
                        preferredDevice: preferred,
                        isFeatureEnabled: enabled,
                        hasSharedFeed: hasShared,
                        wantsThree: provider.wantsThreeMicrophones(),
                        resolvePreferredDevice: resolvePreferred
                    )
                }
                if let threeMicInput = opener(device, true, false) {
                    return threeMicInput
                }
            }
            return try directOpen(device)
        }

        let startJob = RecordingEngineStartJob(
            reservation: startReservation,
            device: preferredInputDevice,
            open: openWithShared,
            openOrdinary: { device in
                threeMicOpener == nil ? try CaptureInputs.open(device, followsFirstChannel: true) : try directOpen(device)
            },
            mayBegin: { calledOff.mayBegin(session) },
            lease: shutdownLease,
            attachPauseStamp: { microphone in
                microphone.attachPauseStampTarget { pauseGate.attachStampSink($0) }
            },
            prepare: { microphone in
                let inputFormat = microphone.format
                guard inputFormat.sampleRate > 0 else {
                    throw AudioCaptureError.engineUnavailable("microphone unavailable")
                }
                let heardAHole: @Sendable () -> Void = { MicrophoneOwner.shared.heardAHole() }
                continuity.begin(with: microphone.kind, onHole: microphone is ThreeMicCaptureInput ? heardAHole : nil)
                isThreeMicTake.withLock { $0 = activeThreeMicProvider != nil && microphone.kind == .builtIn }
                let handler: StampedCaptureHandler
                if let provider = activeThreeMicProvider,
                   let tagged = microphone as? any ThreeMicTaggedCaptureInput,
                   inputFormat.channelCount >= 2 {
                    let rate = Int(inputFormat.sampleRate.rounded())
                    let channels = Int(inputFormat.channelCount)
                    tagged.coldStartPreRoll?.setOnMissing { continuity.recordGap(.seconds($0)) }
                    let rawThreeMic: RecordingRawThreeMicState?
                    if wantsWhisperOwnerRaw,
                       rate == WhisperOwnerRawAudio.sampleRate,
                       channels == WhisperOwnerRawAudio.channelCount {
                        let state = RecordingRawThreeMicState()
                        context.rawThreeMicState = state
                        provider.registerRawAudioDiscard(for: session) { [weak state] in state?.giveUp() }
                        rawThreeMic = state
                    } else {
                        rawThreeMic = nil
                    }
                    if wantsThreeMicJoin {
                        switch provider.joinMode() {
                        case .live:
                            if let liveSession = provider.openLiveSession(sampleRate: rate, channels: channels) {
                                let liveThreeMic = RecordingLiveThreeMicState(
                                    session: liveSession,
                                    takeID: session,
                                    provider: provider,
                                    deviceUID: tagged.threeMicDeviceUID,
                                    preRoll: tagged.coldStartPreRoll
                                )
                                liveThreeMic.registerExternalMarkConsumer()
                                context.liveThreeMicState = liveThreeMic
                                segmentAttachment.setEarlySound { [weak liveThreeMic] in liveThreeMic?.earlySound($0) }
                                handler = makeLiveThreeMicHandler(liveThreeMic, rawThreeMic)
                            } else {
                                // If the live joiner cannot open, continue smoothly on raised 1-mic.
                                let converter = try Self.converter(
                                    from: inputFormat,
                                    to: targetFormat,
                                    factory: converterFactory
                                )
                                let hearsFirst = makeHandler(converter, true, microphone.kind)
                                let hearBeginning = context.hearBeginning(tagged.coldStartPreRoll, by: hearsFirst)
                                handler = { buffer, when, stamp in
                                    hearBeginning(when, stamp)
                                    rawThreeMic?.keep(buffer, isPaused: (stamp ?? pauseGate.currentStamp).isPaused)
                                    hearsFirst(buffer, when, stamp)
                                }
                            }
                        case .offline:
                            // Comparison switch: buffer raw channels and join offline at key release.
                            let converter = try Self.converter(
                                from: inputFormat,
                                to: targetFormat,
                                factory: converterFactory
                            )
                            let hearsFirst = makeHandler(converter, false, microphone.kind)
                            if let session = provider.openSession(sampleRate: rate, channels: channels) {
                                let threeMic = RecordingThreeMicState(
                                    session: session, provider: provider, deviceUID: tagged.threeMicDeviceUID,
                                    rawSampleRate: rate, rawChannels: channels
                                )
                                context.threeMicState = threeMic
                                segmentAttachment.setEarlySound { threeMic.earlySound($0) }
                                if session.joinsPieces { segmentAttachment.setPieces(threeMic) }
                                let hearBeginning = context.hearBeginning(tagged.coldStartPreRoll, by: hearsFirst)
                                handler = { buffer, when, stamp in
                                    hearBeginning(when, stamp)
                                    // What is said while the take is paused is not in it.
                                    let paused = (stamp ?? pauseGate.currentStamp).isPaused
                                    if paused { threeMic.giveUp() }
                                    rawThreeMic?.keep(buffer, isPaused: paused)
                                    threeMic.keep(buffer)
                                    RecordingThreeMicState.raise(buffer)
                                    hearsFirst(buffer, when, stamp)
                                }
                            } else {
                                let hearBeginning = context.hearBeginning(tagged.coldStartPreRoll, by: hearsFirst)
                                handler = { buffer, when, stamp in
                                    hearBeginning(when, stamp)
                                    rawThreeMic?.keep(buffer, isPaused: (stamp ?? pauseGate.currentStamp).isPaused)
                                    RecordingThreeMicState.raise(buffer)
                                    hearsFirst(buffer, when, stamp)
                                }
                            }
                        }
                    } else {
                        // Only the whisper owner rule is on (spatial joiner is off):
                        // keep raised channel 0 as today and hold raw 48 kHz 3-ch in memory.
                        let converter = try Self.converter(
                            from: inputFormat,
                            to: targetFormat,
                            factory: converterFactory
                        )
                        let hearsFirst = makeHandler(converter, true, microphone.kind)
                        let hearBeginning = context.hearBeginning(tagged.coldStartPreRoll, by: hearsFirst)
                        handler = { buffer, when, stamp in
                            hearBeginning(when, stamp)
                            rawThreeMic?.keep(buffer, isPaused: (stamp ?? pauseGate.currentStamp).isPaused)
                            hearsFirst(buffer, when, stamp)
                        }
                    }
                } else {
                    // Resampling is almost always needed: the built-in microphone
                    // outputs 44.1 or 48 kHz, and recognition waits for 16 kHz.
                    let converter = try Self.converter(
                        from: inputFormat,
                        to: targetFormat,
                        factory: converterFactory
                    )
                    // If an enabled three-mic take falls back to the ordinary HAL
                    // opener while a call or recent teardown still holds 3 raw
                    // built-in channels, apply the built-in reference gain once.
                    let raiseRawBuiltIn = ThreeMicSettings.shouldRaiseRawBuiltInFallback(
                        isFeatureEnabled: isThreeMicTake.withLock { $0 },
                        microphoneKind: microphone.kind,
                        channelCount: Int(inputFormat.channelCount),
                        sampleRate: inputFormat.sampleRate
                    )
                    if isThreeMicTake.withLock({ $0 }) {
                        microphone.enableRouteChangeWatching(resolvePreferredDevice: resolvePreferred)
                    }
                    handler = makeHandler(converter, raiseRawBuiltIn, microphone.kind)
                }
                microphone.installStamped(
                    handler,
                    onLost: onLost,
                    onFormatChanged: onInitialFormatChanged
                )
            }
        )
        startWasSubmitted = true
        let startOutcome = await RecordingEngineStartContainment.shared.start(
            reservation: startReservation,
            operation: { startJob.run() },
            onAbandon: {
                // Cancellation may return to the actor/controller long before
                // AVFAudio does. Only the native owner may shut this generation
                // down after its start call finally leaves the framework.
                shutdownLease.schedule()
            }
        )

        switch startOutcome {
        case .started:
            let mayAdopt = recordingStartMayAdopt(
                pendingID: pendingStart?.context.id,
                pendingSession: pendingStart?.context.session,
                pendingURL: pendingStart?.context.url,
                completedID: context.id,
                completedSession: session,
                completedURL: url,
                disposition: disposition.state,
                isTombstoned: sessionTombstones.contains(session) || Task.isCancelled
            )
            guard mayAdopt else {
                if pendingStart?.context.id == context.id {
                    let decision: RecordingAdmissionDecision =
                        disposition.state == .keepInBackground
                        ? .supersedeTechnically
                        : .supersedeDestructively
                    _ = detachPendingStart(
                        matching: context.id,
                        decision: decision,
                        cancelNativeStart: false
                    )
                }
                shutdownLease.schedule()
                throw CancellationError()
            }
            pendingStart = nil
            activeContext = context
            self.microphone = shutdownLease.adopted
            if let adopted = shutdownLease.adopted {
                context.streamHealth.noteStarted(kind: adopted.kind)
            }
            context.watchdogTask = startStreamHealthWatchdog(sessionID: context.id, url: context.url)
            if context.pendingFormatChange {
                context.pendingFormatChange = false
                reopenActiveInput(sessionID: context.id, url: context.url, reason: .formatChange)
            }
            return url

        case let .failed(error):
            endUnansweredStart(context, cancelNativeStart: false)
            shutdownLease.schedule()
            throw error

        case .cancelled:
            // Normal contain/abort already detached this context. Direct task
            // cancellation has no separate owner, so perform the same bounded
            // logical teardown here. Native shutdown stays with `onAbandon` and
            // cannot race the executing start call. A take that is to be kept is
            // told so before its task is cancelled, and `containRecording` may
            // come after it: the sound that has arrived stays.
            endUnansweredStart(context, cancelNativeStart: true)
            throw CancellationError()
        }
    }

    /// A start that brought no microphone leaves nothing to keep, unless its take was
    /// already kept: the wait for it ran out, or something broke in, and the capture has
    /// not heard of it yet. Only the person throws such a take away.
    private func endUnansweredStart(_ context: RecordingContext, cancelNativeStart: Bool) {
        guard pendingStart?.context.id == context.id else { return }
        let isKept = context.disposition.state == .keepInBackground
        if !isKept { _ = context.disposition.requestDelete() }
        _ = detachPendingStart(
            matching: context.id,
            decision: isKept ? .supersedeTechnically : .supersedeDestructively,
            cancelNativeStart: cancelNativeStart
        )
    }

    /// Logical teardown is synchronous with N+1 admission. AVFAudio shutdown,
    /// PCM recovery, writer closure, and deletion remain on their bounded
    /// lanes, so a delayed cleanup message for N can only observe N+1 later and
    /// fail its exact session fence.
    @discardableResult
    private func detachPendingStart(
        matching contextID: UUID,
        decision: RecordingAdmissionDecision,
        cancelNativeStart: Bool
    ) -> Bool {
        guard let pendingStart, pendingStart.context.id == contextID else {
            return false
        }
        precondition(
            decision == .supersedeDestructively
                || decision == .supersedeTechnically
        )

        let context = pendingStart.context
        context.threeMicState?.giveUp()
        context.discardRawThreeMic(provider: threeMicProvider)
        context.segmentAttachment.close()
        context.liveAudioAttachment.setSink(nil)
        wakeFirstFrameWaiters(arrived: false)
        endSessionFirstFrameWaiters(for: context.session)
        context.pcm.closeAdmission()
        context.conversionSequencer.cancelPending()
        self.pendingStart = nil
        legacyBufferedSamples = nil
        if cancelNativeStart {
            RecordingEngineStartContainment.shared.cancel(
                reservation: pendingStart.reservation
            )
        }

        switch decision {
        case .supersedeDestructively:
            context.abortLiveThreeMic()
            let pipeline = context.diskAttachment.takePipeline()
            context.pcm.discard()
            context.freezeRecoveryLease.release()
            if let pipeline {
                pipeline.sink.cancel()
                abandonRecordingWriter(
                    pipeline.writer,
                    managedWriter: pipeline.managedWriter,
                    deleteURL: context.url
                )
            }
        case .supersedeTechnically:
            context.threeMicSeal.markTakeClosing()
            context.diskAttachment.cancelOpeningIfNeeded()
            scheduleCancelledFreezePreservation(
                context: context,
                prefrozen: FrozenPCM(
                    samples: nil,
                    totalSamples: 0,
                    firstFrameAt: nil,
                    recoverySnapshotPending: true
                ),
                sampleRate: sampleRate
            )
        case .accept, .reject:
            preconditionFailure("invalid pending-start detach decision")
        }
        return true
    }

    private func detachSupersededRecordingForAdmission(
        requestedSession: DictationSessionID
    ) -> Bool {
        if let pendingStart {
            let decision = recordingAdmissionDecision(
                activeSession: pendingStart.context.session,
                activeDisposition: pendingStart.context.disposition.state,
                requestedSession: requestedSession
            )
            guard decision == .supersedeDestructively
                    || decision == .supersedeTechnically else {
                return false
            }
            return detachPendingStart(
                matching: pendingStart.context.id,
                decision: decision,
                cancelNativeStart: true
            )
        }

        guard let oldMicrophone = microphone, let context = activeContext else { return false }
        let decision = recordingAdmissionDecision(
            activeSession: context.session,
            activeDisposition: context.disposition.state,
            requestedSession: requestedSession
        )
        guard decision == .supersedeDestructively
                || decision == .supersedeTechnically else {
            return false
        }

        context.threeMicState?.giveUp()
        context.discardRawThreeMic(provider: threeMicProvider)
        context.segmentAttachment.close()
        context.liveAudioAttachment.setSink(nil)
        wakeFirstFrameWaiters(arrived: false)
        endSessionFirstFrameWaiters(for: context.session)
        context.watchdogTask?.cancel()
        context.watchdogTask = nil
        context.cancelReopenTimers()
        context.pcm.closeAdmission()
        context.conversionSequencer.cancelPending()
        microphone = nil
        activeContext = nil
        legacyBufferedSamples = nil
        _ = oldMicrophone // Context's lease retains the exact adopted generation.

        switch decision {
        case .supersedeDestructively:
            context.abortLiveThreeMic()
            let pipeline = context.diskAttachment.takePipeline()
            context.shutdownLease.schedule()
            context.pcm.discard()
            context.freezeRecoveryLease.release()
            if let pipeline {
                pipeline.sink.cancel()
                abandonRecordingWriter(
                    pipeline.writer,
                    managedWriter: pipeline.managedWriter,
                    deleteURL: context.url
                )
            }
        case .supersedeTechnically:
            context.threeMicSeal.markTakeClosing()
            let drain = context.shutdownLease.sealActiveOrDetachingInput()?.drain
            context.diskAttachment.cancelOpeningIfNeeded()
            context.shutdownLease.schedule()
            scheduleCancelledFreezePreservation(
                context: context,
                drain: drain,
                prefrozen: FrozenPCM(
                    samples: nil,
                    totalSamples: 0,
                    firstFrameAt: nil,
                    recoverySnapshotPending: true
                ),
                sampleRate: sampleRate
            )
        case .accept, .reject:
            preconditionFailure("admission decision changed after detach")
        }
        return true
    }

    /// Storage and converter callbacks can finish after their tap was removed.
    /// Route them through the actor and fence by both session identity and URL
    /// so a stale old failure can never interrupt a newer dictation.
    private func currentContext(sessionID: UUID, url: URL) -> RecordingContext? {
        for context in [activeContext, pendingStart?.context].compactMap({ $0 }) {
            if isCurrentRecordingSession(
                activeID: context.id,
                activeURL: context.url,
                reportedID: sessionID,
                reportedURL: url
            ) {
                return context
            }
        }
        return nil
    }

    /// The input stopped the take: the microphone went away, or its ring was full.
    private func reportMicrophoneLost(sessionID: UUID, url: URL) {
        guard let context = currentContext(sessionID: sessionID, url: url) else { return }
        if let active = context.shutdownLease.adopted, Self.lostSound(active) { context.recordRingOverflow() }
        reportLiveFailure(context.didRingOverflow ? .soundLost : .deviceDisconnected, sessionID: sessionID, url: url)
    }

    private static func lostSound(_ input: any CaptureInput) -> Bool {
        (input as? HALCaptureInput)?.hasOverflowed ?? (input as? any ThreeMicTaggedCaptureInput)?.hasRingOverflowed ?? false
    }

    private func reportLiveFailure(
        _ error: AudioCaptureError,
        sessionID: UUID,
        url: URL
    ) {
        guard let context = currentContext(sessionID: sessionID, url: url) else { return }
        context.watchdogTask?.cancel()
        context.watchdogTask = nil
        if context.isThreeMicFeatureEnabled {
            context.cancelReopenTimers()
            context.isReopeningInput = false
        }
        logger.error("Recording interrupted: \(String(describing: error), privacy: .public)")
        failureObserver.submit(session: context.session, error: error)
    }

    private func handleFormatChanged(sessionID: UUID, url: URL) {
        if pendingStart?.context.id == sessionID, pendingStart?.context.url == url {
            pendingStart?.context.pendingFormatChange = true
            return
        }
        if let context = activeContext,
           context.id == sessionID,
           context.url == url,
           context.isThreeMicFeatureEnabled, context.isReopeningInput {
            context.pendingFormatChange = true
            return
        }
        reopenActiveInput(sessionID: sessionID, url: url, reason: .formatChange)
    }

    private func startStreamHealthWatchdog(sessionID: UUID, url: URL) -> Task<Void, Never> {
        let interval = streamHealthPollInterval
        return Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                let keepWatching = await self.evaluateStreamHealth(sessionID: sessionID, url: url)
                if !keepWatching { return }
            }
        }
    }

    private func evaluateStreamHealth(sessionID: UUID, url: URL) -> Bool {
        guard let context = activeContext,
              context.id == sessionID,
              context.url == url else { return false }
        guard !context.isReopeningInput else { return true }
        switch context.streamHealth.evaluate() {
        case .healthy:
            return true
        case .recover:
            reopenActiveInput(sessionID: sessionID, url: url, reason: .stallRecovery)
            return true
        case .failed:
            reportLiveFailure(.noAudioArriving, sessionID: sessionID, url: url)
            return false
        }
    }

    /// Reopens the live microphone in place when the device changes stream
    /// format (Bluetooth A2DP<->HFP, Voice Processing 1ch<->3ch) or stops
    /// delivering usable audio (SCO dropped to exact zeros), without dropping
    /// the active take or losing already-recorded speech.
    private func reopenActiveInput(sessionID: UUID, url: URL, reason: InputReopenReason) {
        guard let context = activeContext,
              context.id == sessionID,
              context.url == url else { return }
        guard !context.isReopeningInput else { return }
        // Latch any ring overflow BEFORE detaching the input so a real audio
        // hole can never be masked by reopening a fresh input.
        if let active = context.shutdownLease.adopted {
            if Self.lostSound(active) {
                context.recordRingOverflow()
                reportLiveFailure(.soundLost, sessionID: sessionID, url: url)
                return
            }
        }
        if reason == .formatChange {
            let limit = context.isThreeMicFeatureEnabled
                ? Self.maxThreeMicReconfigurationsPerTake : Self.maxFormatReconfigurationsPerTake
            guard context.formatReconfigurationCount < limit else {
                reportLiveFailure(.deviceDisconnected, sessionID: sessionID, url: url)
                return
            }
            context.formatReconfigurationCount += 1
        }
        context.isReopeningInput = true
        guard context.isThreeMicFeatureEnabled else {
            return reopenOneMicrophone(context, sessionID: sessionID, url: url, reason: reason)
        }
        // Another device goes on with the take: its three channels are over.
        context.threeMicState?.giveUp()
        context.discardRawThreeMic(provider: threeMicProvider)
        let attempt = RecordingReopenAttempt()
        context.cancelReopenTimers()
        context.activeReopenAttempt = attempt
        let schedule = reopenSchedule
        if schedule.deadline > .zero {
            let attemptID = attempt.id
            context.reopenTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: schedule.deadline)
                guard !Task.isCancelled else { return }
                await self?.handleReopenTimedOut(
                    sessionID: sessionID,
                    url: url,
                    attemptID: attemptID,
                    reason: reason
                )
            }
        }
        let lease = context.shutdownLease
        let previousInput = context.shutdownLease.detachForReplacement()
        let openInput = openInput
        let preferredInputDevice = preferredInputDevice
        let converterFactory = converterFactory
        let targetFormat = context.targetFormat
        let makeHandler = context.makeHandler
        let onLost = context.onLost
        let sampleObserver = sampleObserver
        let pauseGate = context.pauseGate

        let formatChangedOnce = OnceFlag()
        let onNextFormatChanged: @Sendable () -> Void = { [weak self] in
            guard formatChangedOnce.claim() else { return }
            Task { [weak self] in
                await self?.handleFormatChanged(sessionID: sessionID, url: url)
            }
        }

        Self.threeMicReopenQueue.async { [weak self] in
            if let previousInput {
                let overflowedBeforeStop = Self.lostSound(previousInput)
                previousInput.stop()
                context.threeMicState?.giveUp()
                let overflowedAfterStop = Self.lostSound(previousInput)
                lease.finishDetachingReplacement(previousInput)
                if overflowedBeforeStop || overflowedAfterStop {
                    context.recordRingOverflow()
                    Task { [weak self] in
                        await self?.reportLiveFailure(.soundLost, sessionID: sessionID, url: url)
                    }
                    return
                }
            }
            // Share one seal with release/recovery: flush + append the live
            // joiner's <= 96 ms tail strictly before opening the replacement
            // one-microphone device, and never touch the joiner if release or
            // containment already claimed take-end.
            switch context.threeMicSeal.claimForDeviceFallback() {
            case .takeClosed:
                return
            case .execute:
                let hitLimit = context.flushLiveThreeMicLocked(
                    forDeviceFallback: true,
                    sampleObserver: sampleObserver,
                    onMemoryLimitReached: { [weak self] in
                        Task { [weak self] in
                            await self?.reportMemoryLimitReached(sessionID: sessionID, url: url)
                        }
                    }
                )
                context.threeMicSeal.finishFlush()
                if hitLimit { return }
            case .alreadyDone:
                break
            }
            context.seamClock.markSeamOpened()
            guard !attempt.isCancelled, !context.threeMicSeal.isTakeClosed, lease.canReopen else {
                return
            }
            let reopenStarted = ContinuousClock.now
            var retryIndex = 0
            var outcome: Result<any CaptureInput, AudioCaptureError> = .failure(
                .engineUnavailable("microphone unavailable")
            )
            while true {
                guard !attempt.isCancelled, !context.threeMicSeal.isTakeClosed, lease.canReopen else {
                    return
                }
                do {
                    let nextInput = try openInput(preferredInputDevice())
                    let inputFormat = nextInput.format
                    guard inputFormat.sampleRate > 0 else {
                        nextInput.stop()
                        throw AudioCaptureError.engineUnavailable("microphone unavailable")
                    }
                    let converter: AVAudioConverter?
                    do {
                        converter = try Self.converter(
                            from: inputFormat,
                            to: targetFormat,
                            factory: converterFactory
                        )
                    } catch {
                        nextInput.stop()
                        throw error
                    }
                    nextInput.attachPauseStampTarget { pauseGate.attachStampSink($0) }
                    nextInput.enableRouteChangeWatching(resolvePreferredDevice: preferredInputDevice)
                    let raiseRawBuiltIn = ThreeMicSettings.shouldRaiseRawBuiltInFallback(
                        isFeatureEnabled: context.isThreeMicFeatureEnabled,
                        microphoneKind: nextInput.kind,
                        channelCount: Int(inputFormat.channelCount),
                        sampleRate: inputFormat.sampleRate
                    )
                    if !nextInput.handlerMayFollowStart {
                        nextInput.installStamped(
                            makeHandler(converter, raiseRawBuiltIn, nextInput.kind),
                            onLost: onLost,
                            onFormatChanged: onNextFormatChanged
                        )
                    }
                    // The old stop, open and converter setup can all outlive this take.
                    guard !attempt.isCancelled, !context.threeMicSeal.isTakeClosed, lease.canReopen else {
                        nextInput.stop()
                        return
                    }
                    // Reset continuity anchor and stream health BEFORE start() so the
                    // replacement input's very first audio callback sees the new device
                    // kind (e.g. Bluetooth initial silence grace) and fresh sample clock.
                    context.continuity.begin(with: nextInput.kind)
                    switch reason {
                    case .formatChange:
                        context.streamHealth.noteReconfigured(kind: nextInput.kind, mayBeginSilent: true)
                    case .stallRecovery:
                        context.streamHealth.noteRestarted(kind: nextInput.kind)
                    }
                    do {
                        try nextInput.start()
                    } catch {
                        nextInput.stop()
                        throw error
                    }
                    if nextInput.handlerMayFollowStart {
                        nextInput.installStamped(
                            makeHandler(converter, raiseRawBuiltIn, nextInput.kind),
                            onLost: onLost,
                            onFormatChanged: onNextFormatChanged
                        )
                    }
                    // Atomically claim completion and hand stop/seal ownership to the lease
                    // right after start succeeds so neither a racing timeout nor concurrent
                    // release/Escape/sleep can leak or spuriously fail this input.
                    guard !context.threeMicSeal.isTakeClosed,
                          attempt.tryComplete(),
                          lease.installReplacement(nextInput) else {
                        nextInput.stop()
                        return
                    }
                    outcome = .success(nextInput)
                    break
                } catch let error as AudioCaptureError {
                    outcome = .failure(error)
                } catch {
                    outcome = .failure(.engineUnavailable(error.localizedDescription))
                }
                guard let delay = schedule.nextRetryDelay(
                          retryIndex: retryIndex,
                          elapsed: reopenStarted.duration(to: .now)
                      ) else {
                    break
                }
                retryIndex += 1
                guard attempt.wait(delay) else { return }
            }

            let attemptID = attempt.id
            Task { [weak self] in
                await self?.finishReopenActiveInput(
                    sessionID: sessionID,
                    url: url,
                    attemptID: attemptID,
                    reason: reason,
                    outcome: outcome
                )
            }
        }
    }

    private func handleReopenTimedOut(
        sessionID: UUID,
        url: URL,
        attemptID: UUID,
        reason: InputReopenReason
    ) {
        guard let context = activeContext,
              context.id == sessionID,
              context.url == url,
              context.activeReopenAttempt?.id == attemptID,
              context.activeReopenAttempt?.cancel() == true else {
            return
        }
        context.cancelReopenTimers()
        context.isReopeningInput = false
        context.pendingFormatChange = false
        let failure: AudioCaptureError = reason == .formatChange ? .deviceDisconnected : .noAudioArriving
        reportLiveFailure(failure, sessionID: sessionID, url: url)
    }

    private func finishReopenActiveInput(
        sessionID: UUID,
        url: URL,
        attemptID: UUID,
        reason: InputReopenReason,
        outcome: Result<any CaptureInput, AudioCaptureError>
    ) {
        guard let context = activeContext,
              context.id == sessionID,
              context.url == url,
              context.activeReopenAttempt?.id == attemptID else {
            // If `outcome` succeeded, `lease.installReplacement` already transferred
            // stop ownership to `shutdownLease` (or stopped it synchronously).
            return
        }
        context.reopenTimeoutTask?.cancel()
        context.reopenTimeoutTask = nil
        context.activeReopenAttempt = nil
        context.isReopeningInput = false

        switch outcome {
        case let .success(nextInput):
            self.microphone = nextInput
            if context.pendingFormatChange {
                context.pendingFormatChange = false
                reopenActiveInput(sessionID: sessionID, url: url, reason: .formatChange)
            }
        case .failure:
            let failure: AudioCaptureError = reason == .formatChange ? .deviceDisconnected : .noAudioArriving
            reportLiveFailure(failure, sessionID: sessionID, url: url)
        }
    }

    /// The same for a take with one microphone: the three microphones are off.
    private func reopenOneMicrophone(
        _ context: RecordingContext, sessionID: UUID, url: URL, reason: InputReopenReason
    ) {
        let lease = context.shutdownLease
        let previousInput = context.shutdownLease.detachForReplacement()
        let openInput = openInput
        let preferredInputDevice = preferredInputDevice
        let converterFactory = converterFactory
        let targetFormat = context.targetFormat
        let makeHandler = context.makeHandler
        let onLost = context.onLost
        let pauseGate = context.pauseGate

        let formatChangedOnce = OnceFlag()
        let onNextFormatChanged: @Sendable () -> Void = { [weak self] in
            guard formatChangedOnce.claim() else { return }
            Task { [weak self] in
                await self?.handleFormatChanged(sessionID: sessionID, url: url)
            }
        }

        Self.reopenQueue.async { [weak self] in
            let teardownStarted = ContinuousClock.now
            if let previousInput {
                let overflowedBeforeStop = Self.lostSound(previousInput)
                previousInput.stop()
                let overflowedAfterStop = Self.lostSound(previousInput)
                lease.finishDetachingReplacement(previousInput)
                if overflowedBeforeStop || overflowedAfterStop {
                    context.recordRingOverflow()
                    Task { [weak self] in
                        await self?.reportLiveFailure(.soundLost, sessionID: sessionID, url: url)
                    }
                    return
                }
            }
            guard !context.threeMicSeal.isTakeClosed, lease.canReopen else {
                return
            }
            let outcome: Result<any CaptureInput, AudioCaptureError>
            do {
                let nextInput = try openInput(preferredInputDevice())
                let inputFormat = nextInput.format
                guard inputFormat.sampleRate > 0 else {
                    nextInput.stop()
                    throw AudioCaptureError.engineUnavailable("microphone unavailable")
                }
                nextInput.attachPauseStampTarget { pauseGate.attachStampSink($0) }
                let converter = try Self.converter(
                    from: inputFormat,
                    to: targetFormat,
                    factory: converterFactory
                )
                if !nextInput.handlerMayFollowStart {
                    nextInput.installStamped(
                        makeHandler(converter, false, nextInput.kind),
                        onLost: onLost,
                        onFormatChanged: onNextFormatChanged
                    )
                }
                // The old stop, open and converter setup can all outlive this take.
                guard !context.threeMicSeal.isTakeClosed, lease.canReopen else {
                    nextInput.stop()
                    return
                }
                context.continuity.begin(with: nextInput.kind)
                do {
                    try nextInput.start()
                } catch {
                    nextInput.stop()
                    throw error
                }
                if nextInput.handlerMayFollowStart {
                    nextInput.installStamped(
                        makeHandler(converter, false, nextInput.kind),
                        onLost: onLost,
                        onFormatChanged: onNextFormatChanged
                    )
                }
                context.continuity.recordGap(teardownStarted.duration(to: .now))
                outcome = .success(nextInput)
            } catch let error as AudioCaptureError {
                outcome = .failure(error)
            } catch {
                outcome = .failure(.engineUnavailable(error.localizedDescription))
            }

            Task { [weak self] in
                await self?.finishReopeningOneMicrophone(
                    sessionID: sessionID,
                    url: url,
                    reason: reason,
                    outcome: outcome
                )
            }
        }
    }

    private func finishReopeningOneMicrophone(
        sessionID: UUID,
        url: URL,
        reason: InputReopenReason,
        outcome: Result<any CaptureInput, AudioCaptureError>
    ) {
        guard let context = activeContext,
              context.id == sessionID,
              context.url == url else {
            if case let .success(orphaned) = outcome {
                Self.reopenQueue.async { orphaned.stop() }
            }
            return
        }
        context.isReopeningInput = false

        switch outcome {
        case let .success(nextInput):
            guard context.shutdownLease.installReplacement(nextInput) else {
                Self.reopenQueue.async { nextInput.stop() }
                return
            }
            self.microphone = nextInput
            context.continuity.begin(with: nextInput.kind)
            switch reason {
            case .formatChange:
                context.streamHealth.noteReconfigured(kind: nextInput.kind)
            case .stallRecovery:
                context.streamHealth.noteRestarted(kind: nextInput.kind)
            }
        case .failure:
            let failure: AudioCaptureError = reason == .formatChange ? .deviceDisconnected : .noAudioArriving
            reportLiveFailure(failure, sessionID: sessionID, url: url)
        }
    }

    private func reportMemoryLimitReached(sessionID: UUID, url: URL) {
        guard let context = currentContext(sessionID: sessionID, url: url) else { return }
        memoryLimitObserver.submit(session: context.session)
    }

    private func markFirstFrame(
        sessionID: UUID,
        at instant: ContinuousClock.Instant,
        hostSeconds: Double? = nil
    ) {
        let context: RecordingContext? =
            activeContext?.id == sessionID ? activeContext :
            pendingStart?.context.id == sessionID ? pendingStart?.context : nil
        guard let context else { return }
        if firstBufferAt == nil {
            let resolvedHost = hostSeconds ?? LipMonotonicClock.seconds(for: instant)
            firstBufferAt = instant
            firstBufferHostSeconds = resolvedHost
            // Only now the microphone actually hears: before this line the sound
            // confirmation would fool the person by a tenth of a second, and
            // the first word would disappear into silence.
            wakeFirstFrameWaiters(arrived: true)
            recordSessionFirstFrame(context.session, hostSeconds: resolvedHost)
        }
    }

    private func markAwake(sessionID: UUID) {
        guard activeContext?.id == sessionID || pendingStart?.context.id == sessionID else {
            return
        }
        isAwake = true
        answerAwakeWaiters(true)
    }

    public func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        let recording = try await freezeRecording()
        do {
            _ = try await recording.durableURL()
        } catch {
            legacyBufferedSamples = nil
            throw AudioCaptureError.writeFailed(String(describing: error))
        }
        legacyBufferedSamples = recording.samples
        return (recording.url, recording.duration)
    }

    public func freezeRecording() async throws -> CapturedRecording {
        try await freezeActiveRecording(expectedSession: nil, expectedURL: nil)
    }

    /// Production stop is fenced by the URL returned from `startRecording`.
    /// A stale controller finalizer therefore cannot detach a newer session.
    public func freezeRecording(expectedURL: URL) async throws -> CapturedRecording {
        try await freezeActiveRecording(expectedSession: nil, expectedURL: expectedURL)
    }

    /// Both identities are checked while isolated to this actor and before the
    /// engine/context is detached. A late stop from N can never freeze N+1.
    public func freezeRecording(
        session: DictationSessionID,
        expectedURL: URL
    ) async throws -> CapturedRecording {
        try await freezeActiveRecording(
            expectedSession: session,
            expectedURL: expectedURL
        )
    }

    private func freezeActiveRecording(
        expectedSession: DictationSessionID?,
        expectedURL: URL?
    ) async throws -> CapturedRecording {
        guard microphone != nil, let context = activeContext else {
            throw AudioCaptureError.notRecording
        }
        guard captureRequestMatches(
            activeSession: context.session,
            activeURL: context.url,
            expectedSession: expectedSession,
            expectedURL: expectedURL
        ) else {
            throw AudioCaptureError.notRecording
        }
        // You can no longer wait for the frame: the recording ends. Otherwise, start the session,
        // hanging on a silent device, would never let go.
        wakeFirstFrameWaiters(arrived: false)

        // One seal shared with in-take replacement: prevent any replacement
        // from starting a new flush or opening a new mic, seal the active or
        // currently detaching input ring, then drain -> flush -> append -> close
        // in strict order before freezing PCM.
        context.threeMicSeal.markTakeClosing()
        context.cancelReopenTimers()
        context.watchdogTask?.cancel()
        context.watchdogTask = nil
        let seal = context.shutdownLease.sealActiveOrDetachingInput()
        if seal?.overflowed == true {
            context.recordRingOverflow()
        }
        let drain = seal?.drain
        // The worker can report a dropped cycle after the session detaches.
        // An interrupted take already being saved for Retry still needs its PCM.
        let overflowFailure: AudioCaptureError? = context.didRingOverflow && context.disposition.state == .active
            ? .soundLost : nil
        // With one microphone nothing is joined: what the ring holds is the end.
        let joins = context.isThreeMicFeatureEnabled
        if drain == nil, !joins { context.pcm.closeAdmission() }
        self.microphone = nil
        activeContext = nil
        context.shutdownLease.schedule()

        // 1. Wait for the active or detaching input's worker to drain every
        //    accepted cycle. Cancellation ends the wait and transfers the
        //    joiner into background recovery instead of discarding it.
        if let drain {
            for await _ in drain {}
        }
        // 2. Flush + append the live joiner once (or wait for replacement's
        //    already-claimed flush + append to finish) before closing PCM.
        if joins, !Task.isCancelled {
            let claim = await context.threeMicSeal.claimOrWaitForFlush(reason: .takeEnd)
            if claim == .execute {
                let contextID = context.id
                let contextURL = context.url
                _ = context.flushLiveThreeMicLocked(
                    forDeviceFallback: false,
                    sampleObserver: sampleObserver,
                    onMemoryLimitReached: { [weak self] in
                        Task { [weak self] in
                            await self?.reportMemoryLimitReached(sessionID: contextID, url: contextURL)
                        }
                    }
                )
                context.threeMicSeal.finishFlush()
            }
        }
        if joins, Task.isCancelled {
            context.discardRawThreeMic(provider: threeMicProvider)
            context.conversionSequencer.cancelPending()
            _ = context.disposition.keepInBackground()
            context.diskAttachment.cancelOpeningIfNeeded()
            endSessionFirstFrameWaiters(for: context.session)
            scheduleCancelledFreezePreservation(
                context: context,
                drain: drain,
                prefrozen: FrozenPCM(
                    samples: nil,
                    totalSamples: 0,
                    firstFrameAt: nil,
                    recoverySnapshotPending: true
                ),
                sampleRate: sampleRate
            )
            throw CancellationError()
        }
        // 3. Close hardware admission strictly after drain -> flush -> append.
        context.pcm.closeAdmission()
        var frozen = await context.pcm.freeze()
        if timingSessionID == context.id, firstBufferAt == nil {
            firstBufferAt = frozen.firstFrameAt
            if let firstAt = frozen.firstFrameAt {
                let resolved = LipMonotonicClock.seconds(for: firstAt)
                firstBufferHostSeconds = resolved
                recordSessionFirstFrame(context.session, hostSeconds: resolved)
            }
        }
        endSessionFirstFrameWaiters(for: context.session)

        if Task.isCancelled {
            context.discardRawThreeMic(provider: threeMicProvider)
            context.conversionSequencer.cancelPending()
            // A deadline/cancel can fire while a converter callback is stuck.
            // The foreground waiter returns promptly, while recovery keeps the
            // joiner and attached disk pipeline so the tail is flushed once
            // before snapshotting and closing.
            _ = context.disposition.keepInBackground()
            context.diskAttachment.cancelOpeningIfNeeded()
            scheduleCancelledFreezePreservation(
                context: context,
                prefrozen: frozen,
                sampleRate: sampleRate
            )
            throw CancellationError()
        }
        let pipeline = context.diskAttachment.takePipeline()

        // A take of the three microphones is read, checked and cleaned as their
        // joined sound. One already read in pieces stays the first one's, where they
        // weren't joined piece by piece.
        var isJoined = false, isOneMicrophone = !context.wasJoinedLive
        var quietEnroller = context.takeQuietDirectionEnroller()
        var aimSigns: AimSigns?, pieceSigns: [(range: Range<Int>, signs: AimSigns)] = []
        if let threeMic = context.threeMicState, context.captureFailure.recordedFailure == nil,
           overflowFailure == nil, let heard = frozen.samples {
            let hasLeft = context.segmentAttachment.drainConsumedSampleCount() > 0
            if !hasLeft, let result = await threeMic.wholeTake(heard) {
                frozen = FrozenPCM(samples: result.joined, totalSamples: result.joined.count, firstFrameAt: frozen.firstFrameAt)
                (isJoined, isOneMicrophone, aimSigns) = (true, false, result.signs)
                quietEnroller?.discard()
                quietEnroller = result.quietEnroller
            } else if hasLeft || heard.count > AimedPieces.longest, let result = threeMic.longTake(heard) {
                frozen = FrozenPCM(samples: result.joined, totalSamples: result.joined.count, firstFrameAt: frozen.firstFrameAt)
                (isJoined, isOneMicrophone, pieceSigns) = (true, false, result.signs)
            }
        }
        // Joined while the person spoke: the start joined exactly, or in a quiet room one
        // microphone's. Only where the take is the joiner's to the last sample.
        if let back = context.lookedBack, context.captureFailure.recordedFailure == nil,
           overflowFailure == nil, let heard = frozen.samples, heard.count == back.count,
           context.segmentAttachment.drainConsumedSampleCount() == 0,
           let joined = ThreeMicLookBack.joined(heard, again: back.again, from: back.before) {
            frozen = FrozenPCM(samples: joined, totalSamples: joined.count, firstFrameAt: frozen.firstFrameAt)
            (isJoined, isOneMicrophone) = (true, !back.isJoined && back.again.count == heard.count - back.before)
        }

        let rawThreeMic = context.takeRawThreeMicState()
        threeMicProvider?.unregisterRawAudioDiscard(for: context.session)
        var recording = finalizeRecordingContext(
            context,
            pipeline: pipeline,
            frozen: frozen,
            sampleRate: sampleRate
        )
        recording.isJoinedAtRelease = isJoined
        recording.holdsSeveralMicrophones = !isOneMicrophone
        recording.aimSigns = aimSigns
        recording.pieceSigns = pieceSigns
        let noSegments = recording.consumedSampleCount == 0
        if context.captureFailure.recordedFailure == nil,
           overflowFailure == nil,
           !context.didRingOverflow,
           recording.microphone?.kind == .builtIn {
            if noSegments {
                recording.quietThreeMicDirection = quietEnroller
            } else {
                quietEnroller?.discard()
            }
            recording.rawThreeMic48k = rawThreeMic?.finish(allowQuietPlace: noSegments)
        } else {
            quietEnroller?.discard()
            rawThreeMic?.giveUp()
        }
        if let fatalCaptureFailure = context.captureFailure.recordedFailure ?? overflowFailure {
            // Give a converter failure priority. Keep damaged takes for recovery.
            recording.quietThreeMicDirection?.discard()
            recording.quietThreeMicDirection = nil
            recording.rawThreeMic48k?.discard()
            recording.rawThreeMic48k = nil
            _ = context.disposition.keepInBackground()
            scheduleTechnicalRecordingPreservation(
                recording,
                lease: context.freezeRecoveryLease
            )
            throw fatalCaptureFailure
        }

        context.freezeRecoveryLease.release()
        noteWhoWasAimedAt(in: recording, by: context.disposition)
        return recording
    }

    /// A take that was aimed can say something about the next one (`LastWhisper`). Takes count in
    /// the order in which they were said, and one that the person threw away doesn't.
    private func noteWhoWasAimedAt(in recording: CapturedRecording, by take: RecordingDisposition) {
        let signs = recording.aimSigns.map { [$0] } ?? recording.pieceSigns.map { $0.signs }
        guard !signs.isEmpty, let provider = threeMicProvider, provider.isEnabled(),
              let samples = recording.firstPiece, let deliver = provider.afterWriting(samples, signs: signs) else { return }
        let before = learning
        learning = Task.detached(priority: .utility) {
            await before?.value
            // The words come first, and until they are there Esc can still take it all back.
            let latest = ContinuousClock.now + Self.longestWaitToLearn
            while take.isInWork, .now < latest { try? await Task.sleep(for: .milliseconds(200)) }
            guard .now < latest, take.unconfirmedWords == nil else { return }
            // Still not written: Esc can take it back, so it doesn't count.
            guard !take.isInWork, !take.isDeleted else { return }
            deliver()
        }
    }

    /// Aiming is on: what asks macOS for the three microphones is made now, and nobody hears it.
    /// macOS is asked when the next take ends.
    public static func wantThreeMicrophones() { MicrophoneOwner.shared.want(true) }

    /// Ramble has just asked for a whisper, so they are there when it comes.
    /// - Parameter device: the microphone that was chosen in Ramble. Nil: whichever the Mac has.
    public static func getThreeMicrophonesReady(on device: AudioDeviceID?) {
        MicrophoneOwner.shared.want(true, next: ThreeMicCaptureInput.usualMicrophone(device))
    }

    /// Aiming was switched off, or a lesson has begun.
    public static func stopWantingThreeMicrophones() { MicrophoneOwner.shared.want(false) }

    /// The screen was locked, or the Mac goes to sleep.
    public static func letThreeMicrophonesGo() { MicrophoneOwner.shared.letGo() }

    public nonisolated func callOffStart(of session: DictationSessionID) -> Bool { calledOff.callOff(session) }

    public func takeBufferedSamples() async -> [Float]? {
        guard let samples = legacyBufferedSamples, !samples.isEmpty else { return nil }
        legacyBufferedSamples = nil
        return samples
    }

    /// Technical containment is deliberately different from user abort. It
    /// fences the exact session and detaches AVFAudio promptly, but preserves
    /// any complete raw WAV or bounded PCM prefix for launch-time recovery.
    /// An absent/stale context is a no-op: in particular `expectedURL` is never
    /// unlinked here because a late finalizer may already own that file.
    public func containRecording(
        session: DictationSessionID,
        expectedURL: URL?
    ) async {
        sessionTombstones.recordCancellation(session)
        endSessionFirstFrameWaiters(for: session)
        RecordingWriterOpenCoordinator.shared.cancel(session: session)

        if let pendingStart,
           captureRequestMatches(
               activeSession: pendingStart.context.session,
               activeURL: pendingStart.context.url,
               expectedSession: session,
               expectedURL: expectedURL
           ) {
            _ = pendingStart.context.disposition.keepInBackground()
            _ = detachPendingStart(
                matching: pendingStart.context.id,
                decision: .supersedeTechnically,
                cancelNativeStart: true
            )
            return
        }

        guard microphone != nil, let context = activeContext,
              captureRequestMatches(
                  activeSession: context.session,
                  activeURL: context.url,
                  expectedSession: session,
                  expectedURL: expectedURL
              ) else {
            return
        }

        // Technical recovery owns every late path unless Escape already won.
        // Keep the live three-mic joiner and any attached disk pipeline alive
        // so queued ring cycles and the joiner's <= 128 ms tail are flushed
        // once into both PCM and disk before snapshotting or closing.
        _ = context.disposition.keepInBackground()
        context.threeMicSeal.markTakeClosing()
        let drain = context.shutdownLease.sealActiveOrDetachingInput()?.drain
        context.threeMicState?.giveUp()
        context.discardRawThreeMic(provider: threeMicProvider)
        context.segmentAttachment.close()
        context.liveAudioAttachment.setSink(nil)
        wakeFirstFrameWaiters(arrived: false)
        endSessionFirstFrameWaiters(for: context.session)
        context.watchdogTask?.cancel()
        context.watchdogTask = nil
        context.cancelReopenTimers()
        context.diskAttachment.cancelOpeningIfNeeded()
        self.microphone = nil
        activeContext = nil
        legacyBufferedSamples = nil
        context.shutdownLease.schedule()

        // Allow a healthy sealed ring worker a short bounded grace to land its
        // final cycles before closing hardware admission and flushing the joiner.
        await drainRingWithGrace(drain)
        context.pcm.closeAdmission()
        context.conversionSequencer.cancelPending()
        await context.pcm.waitForCallbacksOrGrace()
        await context.flushLiveThreeMicForRecovery()
        let frozen = await context.pcm.recoverAfterCancelledFreeze(callbackGrace: .zero) {
            context.disposition.state != .deleteRequested
        }
        let pipeline = context.diskAttachment.takePipeline()
        let recording = finalizeRecordingContext(
            context,
            pipeline: pipeline,
            frozen: frozen,
            sampleRate: sampleRate
        )
        // Storage milestones are also detached from this lifecycle call. The
        // exact recovery lease remains owned until preservation completes.
        scheduleTechnicalRecordingPreservation(
            recording,
            lease: context.freezeRecoveryLease
        )
    }

    public func abortRecording() async {
        await abortActiveRecording(expectedSession: nil, expectedURL: nil)
    }

    public func abortRecording(expectedURL: URL?) async {
        await abortActiveRecording(expectedSession: nil, expectedURL: expectedURL)
    }

    /// Session identity is mandatory on the production path. A nil URL while
    /// the start call is still preparing is scoped to this session, not a
    /// wildcard capable of stopping whichever recording becomes active next.
    public func abortRecording(session: DictationSessionID, expectedURL: URL?) async {
        await abortActiveRecording(expectedSession: session, expectedURL: expectedURL)
    }

    private func abortActiveRecording(
        expectedSession: DictationSessionID?,
        expectedURL: URL?
    ) async {
        if let expectedSession {
            // This also covers abort-before-start: actor mailbox order may let
            // cancel arrive first, and the later start must not resurrect it.
            sessionTombstones.recordCancellation(expectedSession)
            endSessionFirstFrameWaiters(for: expectedSession)
            RecordingWriterOpenCoordinator.shared.cancel(session: expectedSession)
        }
        if let pendingStart {
            guard captureRequestMatches(
                activeSession: pendingStart.context.session,
                activeURL: pendingStart.context.url,
                expectedSession: expectedSession,
                expectedURL: expectedURL
            ) else {
                if let expectedURL, expectedURL != pendingStart.context.url {
                    RecordingFileDisposer.shared.submit(expectedURL)
                }
                return
            }
            _ = pendingStart.context.disposition.requestDelete()
            _ = detachPendingStart(
                matching: pendingStart.context.id,
                decision: .supersedeDestructively,
                cancelNativeStart: true
            )
            return
        }
        if let activeContext,
           !captureRequestMatches(
               activeSession: activeContext.session,
               activeURL: activeContext.url,
               expectedSession: expectedSession,
               expectedURL: expectedURL
           ) {
            // The requested session has already frozen (or a newer one owns
            // the microphone). Removing its known path is safe; touching the
            // active engine would cancel somebody else's dictation.
            if let expectedURL, expectedURL != activeContext.url {
                RecordingFileDisposer.shared.submit(expectedURL)
            }
            return
        }
        if activeContext == nil {
            if let expectedURL { RecordingFileDisposer.shared.submit(expectedURL) }
            return
        }

        wakeFirstFrameWaiters(arrived: false)
        let context = activeContext
        if let context { endSessionFirstFrameWaiters(for: context.session) }
        context?.abortLiveThreeMic()
        context?.threeMicState?.giveUp()
        context?.discardRawThreeMic(provider: threeMicProvider)
        context?.segmentAttachment.close()
        context?.liveAudioAttachment.setSink(nil)
        context?.watchdogTask?.cancel()
        context?.watchdogTask = nil
        context?.cancelReopenTimers()
        context?.pcm.closeAdmission()
        context?.conversionSequencer.cancelPending()
        activeContext = nil
        microphone = nil
        context?.pcm.discard()
        context?.freezeRecoveryLease.release()
        legacyBufferedSamples = nil

        if let pipeline = context?.diskAttachment.takePipeline() {
            pipeline.sink.cancel()
            abandonRecordingWriter(
                pipeline.writer,
                managedWriter: pipeline.managedWriter,
                deleteURL: pipeline.writer.fileURL
            )
        }
        context?.shutdownLease.schedule()
    }

    /// Lightweight non-zero probe for stream-health liveness while the live
    /// three-mic joiner is paused or filling its initial 96 ms pre-roll.
    nonisolated static func extractHealthProbe(from buffer: AVAudioPCMBuffer) -> [Float] {
        guard buffer.frameLength > 0, buffer.format.commonFormat == .pcmFormatFloat32 else { return [] }
        var peak: Float = 0
        for part in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            guard let ptr = part.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = Int(part.mDataByteSize) / MemoryLayout<Float>.size
            let step = max(1, count / 64)
            var i = 0
            while i < count {
                let v = ptr[i]
                if v.isFinite {
                    let av = abs(v)
                    if av > peak { peak = av }
                }
                i += step
            }
        }
        return [peak]
    }

    /// Convert the incoming frame to 16 kHz mono.
    nonisolated static func extractSamples(
        from buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter?,
        target: AVAudioFormat
    ) throws -> [Float] {
        guard let converter else {
            guard let channel = buffer.floatChannelData?[0] else {
                throw AudioCaptureError.unsupportedAudioFormat("the microphone didn't provide Float32 PCM")
            }
            return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }

        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 512
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw AudioCaptureError.unsupportedAudioFormat("couldn't create a 16 kHz mono buffer")
        }

        // Boxes explain to the compiler what is factually true: closure
        // executed synchronously here, and not in another thread.
        let supplied = UncheckedBox(false)
        let input = UncheckedBox(buffer)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
            if supplied.value {
                status.pointee = .noDataNow
                return nil
            }
            supplied.value = true
            status.pointee = .haveData
            return input.value
        }

        if let error {
            throw AudioCaptureError.unsupportedAudioFormat(error.localizedDescription)
        }
        guard status != .error else {
            throw AudioCaptureError.unsupportedAudioFormat("the converter rejected an audio frame")
        }
        guard let channel = output.floatChannelData?[0] else {
            throw AudioCaptureError.unsupportedAudioFormat("the converter didn't return Float32 PCM")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    /// Pure seam to check critical fork: `nil` is only allowed
    /// when no conversion is really needed.
    nonisolated static func converter(
        from source: AVAudioFormat,
        to target: AVAudioFormat,
        factory: ConverterFactory
    ) throws -> AVAudioConverter? {
        guard !formatsMatch(source, target) else { return nil }
        guard let converter = factory(source, target) else {
            throw AudioCaptureError.unsupportedAudioFormat(
                "couldn't convert \(Int(source.sampleRate)) Hz / \(source.channelCount) ch to 16 kHz mono"
            )
        }
        // The first channel, which is what stereo gets by default. Past two
        // channels the converter has no layout to mix from and maps none:
        // every sample came out 0, and a take dictated during a call (three
        // built-in microphones under voice processing) was exact silence.
        converter.channelMap = [0]
        return converter
    }

    /// Rate/channel equality alone is not a safe zero-copy fast path. Int16,
    /// interleaved Float32, and a different channel layout all require an
    /// `AVAudioConverter` before `floatChannelData[0]` can be read correctly.
    nonisolated static func formatsMatch(
        _ source: AVAudioFormat,
        _ target: AVAudioFormat
    ) -> Bool {
        guard source.sampleRate == target.sampleRate,
              source.channelCount == target.channelCount,
              source.commonFormat == target.commonFormat,
              source.isInterleaved == target.isInterleaved else {
            return false
        }
        switch (source.channelLayout, target.channelLayout) {
        case (nil, nil):
            return true
        case let (sourceLayout?, targetLayout?):
            return sourceLayout.isEqual(targetLayout)
        default:
            return false
        }
    }
}

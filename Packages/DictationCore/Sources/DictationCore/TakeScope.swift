import Foundation

/// Everything one dictation owns across its asynchronous steps: its session
/// identity, its cancellation state, and one shared end time for all optional
/// work after key-up (cleaner, whisper check, second ear, camera).
public final class TakeScope: @unchecked Sendable {
    public let id: DictationSessionID
    /// The previous take may finish while this one waits for the microphone.
    var expectsEnglish: Bool { lock.withLock { _expectsEnglish } }
    private var _expectsEnglish: Bool
    /// What time it is for everything that ends with `end`.
    let clock: any LipDeadlineClock
    @MainActor var microphone: String?
    /// A sleep or full buffer can stop this microphone while an older take finishes.
    @MainActor var earlyStopNotice: DictationNotice?
    @MainActor var voiceReading: UsualVoice.Reading?
    /// Outlives the capture buffers so shutdown still reaches a take waiting to paste.
    @MainActor var camera: EnglishHelperReads?
    /// What its sound says about whispering. An answer of nil means: nothing sure.
    @MainActor var whispers: ReadyLatch<WhisperedParts?>?
    private let lock = NSLock()
    private var cancelled = false
    private var optionalEnd: ContinuousClock.Instant?
    private var optionalWaitHandlers: [UUID: @Sendable () -> Void] = [:]
    /// Waits with an end of their own (`inItsOwnTime`), and whether the next key has ended those, too.
    private var ownWaitHandlers: [UUID: @Sendable () -> Void] = [:]
    private var isHurried = false
    private var cancelHandlers: [UUID: @Sendable () -> Void] = [:]
    /// A timely nil is an answer too. Only a missing reply means the wait ended early.
    private struct WhisperReply: Sendable {
        let voice: LeadingEarSource.Voice?
    }

    private struct WhisperCheck {
        let id: UUID
        let task: Task<Void, Never>
        var isDone = false
        var reviewed = false
        var reply: WhisperReply?
        var waiters: [UUID: CheckedContinuation<LeadingEarSource.Voice?, Never>] = [:]
    }
    /// Single-flight whisper voice check keyed by allowed sample ranges so a
    /// pre-refusal full-take check can never poison an allowed-sound check.
    private var whisperChecks: [[Range<Int>]: WhisperCheck] = [:]

    public convenience init(
        id: DictationSessionID = DictationSessionID(), end: ContinuousClock.Instant? = nil, expectsEnglish: Bool = false
    ) {
        self.init(id: id, end: end, expectsEnglish: expectsEnglish, clock: ContinuousClock())
    }

    init(
        id: DictationSessionID = DictationSessionID(), end: ContinuousClock.Instant? = nil, expectsEnglish: Bool = false,
        clock: any LipDeadlineClock
    ) {
        self.id = id
        _expectsEnglish = expectsEnglish
        self.clock = clock
        optionalEnd = end
    }

    /// The person was asked for an English sentence, whatever they dictated last.
    func expectEnglish() { lock.withLock { _expectsEnglish = true } }

    /// True while this take has not been cancelled and the current task is alive.
    public var isAlive: Bool {
        !Task.isCancelled && lock.withLock { !cancelled }
    }

    /// Explicit cancellation flag for this take (independent of caller Task).
    public var isCancelled: Bool { lock.withLock { cancelled } }

    /// The single shared end time for optional post-key-up work, if anchored.
    public var end: ContinuousClock.Instant? { lock.withLock { optionalEnd } }

    /// Anchors the shared end time once; never starts a fresh deadline later.
    @discardableResult
    public func anchor(at instant: ContinuousClock.Instant) -> ContinuousClock.Instant {
        lock.withLock {
            if let existing = optionalEnd { return existing }
            optionalEnd = instant
            return instant
        }
    }

    /// Tightens the shared end time (or sets it if unanchored). Never extends.
    public func cap(at instant: ContinuousClock.Instant) {
        lock.withLock { optionalEnd = min(optionalEnd ?? instant, instant) }
    }

    /// A tap promoted to hands-free while still opening wasn't the final release.
    func withdrawRelease() { lock.withLock { optionalEnd = nil } }

    /// Time left before `end`, clamped to `<= limit` when `limit` is given so an
    /// ordinary reading never waits longer than its own stage allowance.
    public func remaining(upTo limit: Duration? = nil, now: ContinuousClock.Instant? = nil) -> Duration {
        guard isAlive else { return .zero }
        let now = now ?? clock.now
        let shared = lock.withLock { optionalEnd }.map { max(.zero, now.duration(to: $0)) }
        switch (shared, limit) {
        case let (s?, l?): return min(s, max(.zero, l))
        case let (s?, nil): return s
        case let (nil, l?): return max(.zero, l)
        case (nil, nil): return .zero
        }
    }

    /// Runs optional post-key-up `work` bounded by this take's shared `end`, an
    /// optional stage `limit`, and this take's cancellation / optional-wait abort.
    public func inTime<T: Sendable>(
        upTo limit: Duration? = nil,
        _ work: @escaping @Sendable () async -> T?
    ) async -> T? {
        let now = clock.now
        return await wait(until: now + remaining(upTo: limit, now: now), .shared, work)
    }

    /// For the one helper that may take longer than the end that all others share. The next
    /// key (`endOptionalWaits`) and Escape end it like them.
    func inItsOwnTime<T: Sendable>(
        until cutoff: ContinuousClock.Instant,
        _ work: @escaping @Sendable () async -> T?
    ) async -> T? {
        await wait(until: cutoff, .own, work)
    }

    /// The next key may cut short a second reading, never the check of
    /// whose words we are about to type. Escape still ends both.
    func checkSpeaker<T: Sendable>(
        upTo limit: Duration = .milliseconds(150),
        _ work: @escaping @Sendable () async -> T?
    ) async -> T? {
        await wait(until: clock.now + limit, .speaker, work)
    }

    private enum Wait { case shared, own, speaker }

    private func wait<T: Sendable>(
        until cutoff: ContinuousClock.Instant, _ kind: Wait,
        _ work: @escaping @Sendable () async -> T?
    ) async -> T? {
        let budget = clock.now.duration(to: cutoff)
        guard isAlive, budget > .zero else { return nil }
        let task = Task { [clock] in
            try? await withTranscriptionDeadline(budget, sleep: {
                try await clock.sleep(until: cutoff, tolerance: .zero)
            }) {
                guard self.isAlive, clock.now < cutoff else { return nil as T? }
                return await work()
            }
        }
        let stop = { @Sendable in task.cancel() }
        let token = switch kind {
        case .shared: addOptionalWait(stop)
        case .own: addOwnWait(stop)
        case .speaker: addCancelHandler(stop)
        }
        defer {
            switch kind {
            case .shared: removeOptionalWait(token)
            case .own: lock.withLock { _ = ownWaitHandlers.removeValue(forKey: token) }
            case .speaker: removeCancelHandler(token)
            }
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard isAlive, !task.isCancelled, clock.now < cutoff else { return nil }
        return result
    }

    /// Evaluates `whisperVoice(samples)` at most once per allowed-range key
    /// within this take's shared budget, reusing the result across cleaner
    /// gating, `TakeWriting`, and `whisperLead`.
    func whisperVoice(
        samples: [Float],
        ranges: [Range<Int>]? = nil,
        limit: Duration,
        by listener: @escaping LeadingEarSource.Listener
    ) async -> LeadingEarSource.Voice? {
        guard isAlive else { return nil }
        let key = ranges ?? [samples.indices]
        lock.withLock {
            guard !cancelled, whisperChecks[key] == nil else { return }
            let checkID = UUID()
            let created = Task { [self] in
                let reply = await self.inTime(upTo: limit) { WhisperReply(voice: await listener(samples)) }
                self.finishWhisper(key: key, id: checkID, reply: reply)
            }
            whisperChecks[key] = WhisperCheck(id: checkID, task: created)
        }
        return await awaitWhisper(key)
    }

    /// Only the final speaker review can retry an interrupted scan. Share
    /// the result with later checks of exactly the same allowed sound.
    func reviewVoice(
        samples: [Float], ranges: [Range<Int>], by listener: @escaping LeadingEarSource.Listener
    ) async -> LeadingEarSource.Voice? {
        guard isAlive, remaining() == .zero, lock.withLock({
            guard let check = whisperChecks[ranges], check.isDone, !check.reviewed else { return false }
            whisperChecks[ranges]?.reviewed = true
            return true
        }) else { return nil }
        let reply = await checkSpeaker { WhisperReply(voice: await listener(samples)) }
        lock.withLock { whisperChecks[ranges]?.reply = reply }
        return reply?.voice
    }

    func whisperCheckTimedOut(ranges: [Range<Int>]) -> Bool {
        lock.withLock {
            guard let check = whisperChecks[ranges] else { return false }
            return check.isDone && check.reply == nil
        }
    }

    /// Joins an already-started `whisperVoice` task for `ranges` without
    /// launching a new listener. Caller cancellation unblocks the caller
    /// without cancelling the shared task.
    func existingWhisperVoice(ranges: [Range<Int>]) async -> LeadingEarSource.Voice? {
        guard isAlive, lock.withLock({ !cancelled && whisperChecks[ranges] != nil }) else { return nil }
        return await awaitWhisper(ranges)
    }

    private func awaitWhisper(_ key: [Range<Int>]) async -> LeadingEarSource.Voice? {
        guard isAlive else { return nil }
        let token = UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<LeadingEarSource.Voice?, Never>) in
                let immediate: (done: Bool, value: LeadingEarSource.Voice?) = lock.withLock {
                    guard !cancelled, !Task.isCancelled, let check = whisperChecks[key] else {
                        return (true, nil)
                    }
                    if check.isDone { return (true, check.reply?.voice) }
                    whisperChecks[key]?.waiters[token] = continuation
                    return (false, nil)
                }
                if immediate.done { continuation.resume(returning: immediate.value) }
            }
        } onCancel: {
            let continuation: CheckedContinuation<LeadingEarSource.Voice?, Never>? = lock.withLock {
                whisperChecks[key]?.waiters.removeValue(forKey: token)
            }
            continuation?.resume(returning: nil)
        }
        return isAlive ? result : nil
    }

    private func finishWhisper(key: [Range<Int>], id: UUID, reply: WhisperReply?) {
        let waiters: [CheckedContinuation<LeadingEarSource.Voice?, Never>] = lock.withLock {
            guard var check = whisperChecks[key], check.id == id, !check.isDone else { return [] }
            check.isDone = true
            check.reply = reply
            let waiting = Array(check.waiters.values)
            check.waiters.removeAll(keepingCapacity: false)
            whisperChecks[key] = check
            return waiting
        }
        for continuation in waiters { continuation.resume(returning: reply?.voice) }
    }

    /// Register a cancellation callback for an optional post-key-up wait.
    @discardableResult
    func addOptionalWait(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        let already: Bool = lock.withLock {
            if cancelled || optionalEnd.map({ $0 <= clock.now }) == true { return true }
            optionalWaitHandlers[token] = handler
            return false
        }
        if already { handler() }
        return token
    }

    func removeOptionalWait(_ token: UUID) {
        lock.withLock { _ = optionalWaitHandlers.removeValue(forKey: token) }
    }

    private func addOwnWait(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        let already: Bool = lock.withLock {
            if cancelled || isHurried { return true }
            ownWaitHandlers[token] = handler
            return false
        }
        if already { handler() }
        return token
    }

    /// Cancels only in-flight optional post-key-up waits (for example, when a
    /// released next take needs the recognizer), leaving the take itself alive
    /// so its plain words still paste.
    public func endOptionalWaits() {
        let own = lock.withLock {
            isHurried = true
            defer { ownWaitHandlers.removeAll() }
            return Array(ownWaitHandlers.values)
        }
        endSharedWaits()
        for handler in own { handler() }
    }

    /// The end that they share has come. Whoever waits `inItsOwnTime` goes on.
    func endSharedWaits() {
        cap(at: clock.now)
        let (handlers, inFlightTasks, waiters): (
            [@Sendable () -> Void],
            [Task<Void, Never>],
            [CheckedContinuation<LeadingEarSource.Voice?, Never>]
        ) = lock.withLock {
            let all = Array(optionalWaitHandlers.values)
            optionalWaitHandlers.removeAll(keepingCapacity: false)
            var tasks: [Task<Void, Never>] = []
            var pending: [CheckedContinuation<LeadingEarSource.Voice?, Never>] = []
            for key in Array(whisperChecks.keys) {
                guard var check = whisperChecks[key], !check.isDone else { continue }
                tasks.append(check.task)
                pending.append(contentsOf: check.waiters.values)
                check.isDone = true
                check.reply = nil
                check.waiters.removeAll(keepingCapacity: false)
                whisperChecks[key] = check
            }
            return (all, tasks, pending)
        }
        inFlightTasks.forEach { $0.cancel() }
        for continuation in waiters { continuation.resume(returning: nil) }
        for handler in handlers { handler() }
    }

    /// Register a cancellation callback tied to this take's lifetime.
    @discardableResult
    public func addCancelHandler(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        let already: Bool = lock.withLock {
            if cancelled { return true }
            cancelHandlers[token] = handler
            return false
        }
        if already { handler() }
        return token
    }

    public func removeCancelHandler(_ token: UUID) {
        lock.withLock { _ = cancelHandlers.removeValue(forKey: token) }
    }

    /// Permanently cancels this take and every waiter bound to it.
    public func cancel() {
        let (handlers, whispers, waiters): (
            [@Sendable () -> Void],
            [Task<Void, Never>],
            [CheckedContinuation<LeadingEarSource.Voice?, Never>]
        ) = lock.withLock {
            guard !cancelled else { return ([], [], []) }
            cancelled = true
            let all = Array(optionalWaitHandlers.values) + Array(ownWaitHandlers.values) + Array(cancelHandlers.values)
            optionalWaitHandlers.removeAll(keepingCapacity: false)
            ownWaitHandlers.removeAll()
            cancelHandlers.removeAll(keepingCapacity: false)
            let checks = Array(whisperChecks.values)
            whisperChecks.removeAll(keepingCapacity: false)
            return (all, checks.map(\.task), checks.flatMap { $0.waiters.values })
        }
        whispers.forEach { $0.cancel() }
        for continuation in waiters { continuation.resume(returning: nil) }
        for handler in handlers { handler() }
    }
}
